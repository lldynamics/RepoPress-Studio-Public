import Darwin
import Foundation

/// Publish a complete file beside its staging file without replacing an existing name.
package enum ExclusiveFileWriter {
  package static func write(
    _ data: Data, under root: URL, folder: String = "", name: String, allowSuffix: Bool = false
  ) throws -> String {
    let folders = folder.isEmpty ? [] : folder.components(separatedBy: "/")
    guard root.isFileURL, folders.count <= 64,
      (folders + [name]).allSatisfy({
        !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\0")
      })
    else { throw CocoaError(.fileWriteInvalidFileName) }
    let flags = O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW
    var directory = Darwin.open(root.path, flags)
    guard directory >= 0 else { throw failure() }
    defer { Darwin.close(directory) }
    for component in folders {
      if Darwin.mkdirat(directory, component, 0o755) != 0 && errno != EEXIST {
        throw failure()
      }
      let next = Darwin.openat(directory, component, flags)
      guard next >= 0 else { throw failure() }
      Darwin.close(directory)
      directory = next
    }
    let stage = ".repopress-\(UUID().uuidString).stage"
    let fd = Darwin.openat(
      directory, stage, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw failure() }
    var published = false
    defer {
      Darwin.close(fd)
      if !published { Darwin.unlinkat(directory, stage, 0) }
    }
    try data.withUnsafeBytes { bytes in
      guard let address = bytes.baseAddress else { return }
      var offset = 0
      while offset < bytes.count {
        try Task.checkCancellation()
        let count = Darwin.write(fd, address.advanced(by: offset), bytes.count - offset)
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else { throw failure() }
        offset += count
      }
    }
    guard Darwin.fsync(fd) == 0 else { throw failure() }
    let stem = (name as NSString).deletingPathExtension
    let ext = (name as NSString).pathExtension
    for index in 1...(allowSuffix ? 1000 : 1) {
      try Task.checkCancellation()
      let target = index == 1 ? name : "\(stem)-\(index).\(ext)"
      if Darwin.renameatx_np(directory, stage, directory, target, UInt32(RENAME_EXCL)) == 0 {
        published = true
        return target
      }
      guard errno == EEXIST else { throw failure() }
    }
    throw CocoaError(.fileWriteFileExists)
  }

  private static func failure() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
}
