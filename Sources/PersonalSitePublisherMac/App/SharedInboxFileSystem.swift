import Darwin
import Foundation

/// Descriptor-pinned App Group inbox helpers that prevent symlink or hardlink
/// escapes outside the verified shared container.
enum SharedInboxFileSystem {
  private static let maximumInboxEntries = 512

  static func openVerifiedDirectory(at url: URL) throws -> Int32 {
    let fd = url.path.withCString {
      Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard fd >= 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
    }
    var info = stat()
    guard Darwin.fstat(fd, &info) == 0,
      (info.st_mode & S_IFMT) == S_IFDIR,
      info.st_uid == Darwin.getuid()
    else {
      Darwin.close(fd)
      throw POSIXError(.EACCES)
    }
    return fd
  }

  static func openVerifiedInboxDirectory(under containerURL: URL) throws -> Int32? {
    let containerFD = try openVerifiedDirectory(at: containerURL)
    defer { Darwin.close(containerFD) }
    let inboxFD = "Inbox".withCString {
      Darwin.openat(containerFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard inboxFD >= 0 else {
      if errno == ENOENT { return nil }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
    }
    var info = stat()
    guard Darwin.fstat(inboxFD, &info) == 0,
      (info.st_mode & S_IFMT) == S_IFDIR,
      info.st_uid == Darwin.getuid()
    else {
      Darwin.close(inboxFD)
      throw POSIXError(.EACCES)
    }
    return inboxFD
  }

  static func listEntryNames(inContainer containerURL: URL) throws -> [String] {
    guard let inboxFD = try openVerifiedInboxDirectory(under: containerURL) else { return [] }
    guard let dir = Darwin.fdopendir(inboxFD) else {
      let code = POSIXErrorCode(rawValue: errno) ?? .EACCES
      Darwin.close(inboxFD)
      throw POSIXError(code)
    }
    defer { Darwin.closedir(dir) }

    var names: [String] = []
    while let entry = Darwin.readdir(dir) {
      let name = entryName(from: entry)
      if name == "." || name == ".." || name.hasPrefix(".") { continue }
      names.append(name)
      if names.count >= maximumInboxEntries { break }
    }
    return names.sorted()
  }

  static func removeEntry(named name: String, inContainer containerURL: URL) throws {
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
      throw POSIXError(.EINVAL)
    }
    guard let inboxFD = try openVerifiedInboxDirectory(under: containerURL) else { return }
    defer { Darwin.close(inboxFD) }
    try removeItemRelative(parentFD: inboxFD, name: name, depth: 0)
  }

  static func verifySingleHardlinkRegularFile(
    relativePath: String,
    under containerURL: URL,
    maximumByteCount: Int
  ) throws {
    let components = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(
      String.init)
    guard !components.isEmpty,
      components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else {
      throw POSIXError(.EINVAL)
    }
    var currentFD = try openVerifiedDirectory(at: containerURL)
    defer { Darwin.close(currentFD) }

    for component in components.dropLast() {
      let nextFD = component.withCString {
        Darwin.openat(currentFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      }
      guard nextFD >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
      }
      var dirInfo = stat()
      guard Darwin.fstat(nextFD, &dirInfo) == 0,
        (dirInfo.st_mode & S_IFMT) == S_IFDIR,
        dirInfo.st_uid == Darwin.getuid()
      else {
        Darwin.close(nextFD)
        throw POSIXError(.EACCES)
      }
      Darwin.close(currentFD)
      currentFD = nextFD
    }

    let leaf = components[components.count - 1]
    let fileFD = leaf.withCString {
      Darwin.openat(currentFD, $0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard fileFD >= 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
    }
    defer { Darwin.close(fileFD) }
    var fileInfo = stat()
    guard Darwin.fstat(fileFD, &fileInfo) == 0,
      (fileInfo.st_mode & S_IFMT) == S_IFREG,
      fileInfo.st_uid == Darwin.getuid(),
      fileInfo.st_nlink == 1,
      fileInfo.st_size > 0,
      fileInfo.st_size <= Int64(maximumByteCount)
    else {
      throw POSIXError(.EACCES)
    }
  }

  private static func removeItemRelative(parentFD: Int32, name: String, depth: Int) throws {
    guard depth < 16 else { throw POSIXError(.ELOOP) }
    let childFD = name.withCString {
      Darwin.openat(parentFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }
    if childFD < 0 {
      let code = errno
      if code == ENOTDIR || code == ELOOP {
        guard name.withCString({ Darwin.unlinkat(parentFD, $0, 0) }) == 0 else {
          if errno == ENOENT { return }
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
        }
        return
      }
      if code == ENOENT { return }
      throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EACCES)
    }
    var dirInfo = stat()
    guard Darwin.fstat(childFD, &dirInfo) == 0,
      (dirInfo.st_mode & S_IFMT) == S_IFDIR,
      dirInfo.st_uid == Darwin.getuid()
    else {
      Darwin.close(childFD)
      throw POSIXError(.EACCES)
    }
    guard let dir = Darwin.fdopendir(childFD) else {
      let code = POSIXErrorCode(rawValue: errno) ?? .EACCES
      Darwin.close(childFD)
      throw POSIXError(code)
    }
    defer { Darwin.closedir(dir) }
    var children: [String] = []
    while let entry = Darwin.readdir(dir) {
      let child = entryName(from: entry)
      if child == "." || child == ".." { continue }
      children.append(child)
    }
    for child in children {
      try removeItemRelative(parentFD: Darwin.dirfd(dir), name: child, depth: depth + 1)
    }
    guard name.withCString({ Darwin.unlinkat(parentFD, $0, AT_REMOVEDIR) }) == 0 else {
      if errno == ENOENT { return }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
    }
  }

  private static func entryName(from entry: UnsafeMutablePointer<dirent>) -> String {
    withUnsafePointer(to: entry.pointee.d_name) { ptr in
      ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
        String(cString: $0)
      }
    }
  }
}
