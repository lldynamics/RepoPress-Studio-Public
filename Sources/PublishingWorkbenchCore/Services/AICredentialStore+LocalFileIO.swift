import Darwin
import Foundation

extension AICredentialStore {
  static func writeRestrictedAtomicFile(
    _ data: Data,
    to destinationURL: URL,
    beforeRename: (URL) throws -> Void
  ) throws {
    let unwritable = AICredentialStoreError.unwritableLocalFile("写入失败")
    let directoryURL = destinationURL.deletingLastPathComponent()
    let temporaryURL = directoryURL.appendingPathComponent(
      ".\(destinationURL.lastPathComponent).tmp-\(UUID().uuidString)",
      isDirectory: false
    )
    var needsTemporaryCleanup = true
    defer {
      if needsTemporaryCleanup { Darwin.unlink(temporaryURL.path) }
    }

    let descriptor = temporaryURL.path.withCString {
      Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
    }
    guard descriptor >= 0 else { throw unwritable }
    var closed = false
    defer {
      if !closed { Darwin.close(descriptor) }
    }

    try data.withUnsafeBytes { raw in
      guard let baseAddress = raw.baseAddress else { return }
      var totalWritten = 0
      while totalWritten < raw.count {
        let count = Darwin.write(
          descriptor,
          baseAddress.advanced(by: totalWritten),
          raw.count - totalWritten
        )
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { throw unwritable }
        totalWritten += count
      }
    }
    guard Darwin.fsync(descriptor) == 0 else { throw unwritable }
    let closeResult = Darwin.close(descriptor)
    closed = true
    guard closeResult == 0 else { throw unwritable }

    try beforeRename(temporaryURL)

    var existingInfo = stat()
    if destinationURL.path.withCString({ Darwin.lstat($0, &existingInfo) }) == 0,
      (existingInfo.st_mode & S_IFMT) != S_IFREG
    {
      throw unwritable
    }

    guard Darwin.rename(temporaryURL.path, destinationURL.path) == 0 else { throw unwritable }
    needsTemporaryCleanup = false
  }

  static func ensureRegularNonSymlinkFile(at url: URL) throws {
    var info = stat()
    guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0,
      (info.st_mode & S_IFMT) == S_IFREG
    else {
      throw AICredentialStoreError.unreadableLocalFile("读取失败")
    }
  }
}
