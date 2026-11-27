import Darwin
import Foundation

extension AICredentialStore {
  static let maximumLocalFileByteCount = 1_048_576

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

  /// Opens the local credential file with `O_NOFOLLOW` so validation, permission
  /// tightening, and reading stay pinned to the exact regular file inode.
  static func readRestrictedLocalFile(
    at url: URL,
    fileManager: FileManager,
    excludeFromBackup: (URL) throws -> Void
  ) throws -> Data? {
    let unreadable = AICredentialStoreError.unreadableLocalFile("读取失败")
    let directoryURL = url.deletingLastPathComponent()
    var dirInfo = stat()
    if directoryURL.path.withCString({ Darwin.lstat($0, &dirInfo) }) == 0 {
      guard (dirInfo.st_mode & S_IFMT) == S_IFDIR, dirInfo.st_uid == Darwin.getuid() else {
        throw unreadable
      }
    }

    let descriptor = url.path.withCString {
      Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard descriptor >= 0 else {
      if errno == ENOENT { return nil }
      throw unreadable
    }
    defer { Darwin.close(descriptor) }

    var info = stat()
    guard Darwin.fstat(descriptor, &info) == 0,
      (info.st_mode & S_IFMT) == S_IFREG,
      info.st_uid == Darwin.getuid(),
      info.st_size >= 0,
      info.st_size <= maximumLocalFileByteCount
    else {
      throw unreadable
    }

    if (info.st_mode & 0o777) != 0o600 {
      guard Darwin.fchmod(descriptor, S_IRUSR | S_IWUSR) == 0 else {
        throw unreadable
      }
    }
    try fileManager.setAttributes(
      [.posixPermissions: NSNumber(value: 0o700)],
      ofItemAtPath: directoryURL.path
    )
    try excludeFromBackup(directoryURL)
    try excludeFromBackup(url)

    var data = Data()
    data.reserveCapacity(Int(info.st_size))
    var buffer = [UInt8](repeating: 0, count: 16_384)
    while true {
      let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> ssize_t in
        guard let base = rawBuffer.baseAddress else { return -1 }
        return Darwin.read(descriptor, base, rawBuffer.count)
      }
      if bytesRead < 0 {
        if errno == EINTR { continue }
        throw unreadable
      }
      if bytesRead == 0 { break }
      guard data.count + bytesRead <= maximumLocalFileByteCount else {
        throw unreadable
      }
      data.append(buffer, count: bytesRead)
    }
    return data
  }
}

public enum AICredentialStoreError: LocalizedError, Equatable {
  case emptyToken
  case unreadableLocalFile(String)
  case unwritableLocalFile(String)
  case unsupportedLocalFileVersion(Int)

  public var errorDescription: String? {
    switch self {
    case .emptyToken:
      return CoreL10n.text("API Key 不能为空。")
    case .unreadableLocalFile:
      return CoreL10n.text("本地 AI 凭据配置无法读取，请检查权限或选择其他保存位置。")
    case .unwritableLocalFile:
      return CoreL10n.text("本地 AI 凭据配置无法写入，请检查权限或选择其他保存位置。")
    case .unsupportedLocalFileVersion(let version):
      return CoreL10n.format("本地 AI 凭据配置版本不受支持：%@", String(version))
    }
  }
}
