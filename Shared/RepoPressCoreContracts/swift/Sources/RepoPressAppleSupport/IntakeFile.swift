import Darwin
import Foundation

public enum IntakeFile {
  // Foundation may spell the system temporary directory with the /var alias.
  // Never resolve links inside a caller-provided container or staged path.
  private static func systemPath(_ url: URL) -> String {
    let path = url.path
    if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { return "/private" + path }
    return path
  }

  public static func read(_ url: URL, limit: Int) throws -> Data {
    let fd = Darwin.open(systemPath(url), O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
    guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { file.closeFile() }
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
      info.st_uid == geteuid(), info.st_nlink == 1, info.st_size >= 0, info.st_size <= limit,
      let data = try file.read(upToCount: limit + 1), data.count == info.st_size
    else { throw CocoaError(.fileReadCorruptFile) }
    return data
  }

  // The entire private staging directory is published by rename after all writes succeed.
  public static func write(_ data: Data, to url: URL) throws {
    let parent = Darwin.open(
      systemPath(url.deletingLastPathComponent()), O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY)
    guard parent >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { Darwin.close(parent) }
    let fd = Darwin.openat(
      parent, url.lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try file.write(contentsOf: data)
    try file.close()
  }
}
