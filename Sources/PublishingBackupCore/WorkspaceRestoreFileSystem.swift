import Darwin
import Foundation

/// Pins the selected workspace root. Descendant lookups and mutations never
/// follow a symbolic link, including links in recovery/staging parent paths.
/// This bounds a supplied journal; it does not authenticate its provenance.
package final class WorkspaceRestoreFileSystem {
  package enum Kind: Equatable { case file, directory }

  private static let maximumTraversalDepth = 64

  private struct Anchor {
    var url: URL
    var descriptor: Int32
    var prefix: [String]
  }

  private let rootURL: URL
  private let anchors: [Anchor]

  package init(rootURL: URL, additionalRoots: [URL] = []) throws {
    self.rootURL = rootURL.standardizedFileURL
    var opened = [Anchor]()
    do {
      let root = rootURL.standardizedFileURL
      let rootDescriptor = root.path.withCString {
        Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      }
      guard rootDescriptor >= 0 else { throw Self.failure(root.path) }
      opened.append(Anchor(url: root, descriptor: rootDescriptor, prefix: []))
      for candidate in additionalRoots {
        let scope = candidate.standardizedFileURL
        if opened.contains(where: { anchor in
          let prefix = anchor.url.pathComponents
          return Array(scope.pathComponents.prefix(prefix.count)) == prefix
        }) {
          continue
        }
        // Hold the nearest existing parent, but grant access only to the
        // explicitly configured subtree. Missing parents are opened/created
        // relative to this capability; its unrelated siblings stay forbidden.
        var ancestor = scope.deletingLastPathComponent()
        var prefix = [scope.lastPathComponent]
        while true {
          let descriptor = ancestor.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
          }
          if descriptor >= 0 {
            opened.append(Anchor(url: scope, descriptor: descriptor, prefix: prefix))
            break
          }
          guard errno == ENOENT, ancestor.path != "/" else {
            throw Self.failure(ancestor.path)
          }
          prefix.insert(ancestor.lastPathComponent, at: 0)
          ancestor.deleteLastPathComponent()
        }
      }
      anchors = opened.sorted { $0.url.pathComponents.count > $1.url.pathComponents.count }
    } catch {
      for anchor in opened { Darwin.close(anchor.descriptor) }
      throw error
    }
  }

  deinit { for anchor in anchors { Darwin.close(anchor.descriptor) } }

  package func kind(at url: URL) throws -> Kind? {
    guard let parent = try parent(of: url, allowMissing: true) else { return nil }
    defer { Darwin.close(parent.descriptor) }
    return try entryKind(in: parent.descriptor, name: parent.name, path: url.path)
  }

  package func validate(_ url: URL, expecting expected: Kind, recursive: Bool = false) throws
    -> Bool
  {
    guard let observed = try kind(at: url) else { return false }
    guard observed == expected else { throw CocoaError(.fileReadCorruptFile) }
    if recursive, observed == .directory {
      let descriptor = try directory(at: url)
      defer { Darwin.close(descriptor) }
      try validateTree(descriptor, path: url.path)
    }
    return true
  }

  package func createDirectory(at url: URL, exclusive: Bool = false) throws {
    if exclusive {
      guard let parent = try parent(of: url, create: true) else {
        throw CocoaError(.fileNoSuchFile)
      }
      defer { Darwin.close(parent.descriptor) }
      guard parent.name.withCString({ Darwin.mkdirat(parent.descriptor, $0, 0o700) }) == 0
      else { throw Self.failure(url.path) }
      return
    }
    let descriptor = try directory(at: url, create: true)
    Darwin.close(descriptor)
  }

  package func createFile(at url: URL) throws -> FileHandle {
    guard let parent = try parent(of: url, create: true) else {
      throw CocoaError(.fileNoSuchFile)
    }
    defer { Darwin.close(parent.descriptor) }
    let descriptor = parent.name.withCString {
      Darwin.openat(
        parent.descriptor, $0, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
        S_IRUSR | S_IWUSR)
    }
    guard descriptor >= 0 else { throw Self.failure(url.path) }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  }

  package func write(_ data: Data, to url: URL) throws {
    let handle = try createFile(at: url)
    defer { try? handle.close() }
    try handle.write(contentsOf: data)
    try handle.synchronize()
  }

  package func writeAtomically(
    _ data: Data, to url: URL,
    write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }
  ) throws {
    let temporary = url.deletingLastPathComponent().appendingPathComponent(
      ".\(url.lastPathComponent).writing-\(UUID().uuidString)")
    let handle = try createFile(at: temporary)
    defer {
      try? handle.close()
      try? remove(temporary)
    }
    try write(handle, data)
    try handle.synchronize()
    try handle.close()
    // Publishing is exclusive and atomic. A failed or interrupted temporary
    // write never creates the final transaction marker used by startup.
    try move(from: temporary, to: url)
  }

  package func openFileForReading(at url: URL) throws -> FileHandle {
    guard let parent = try parent(of: url) else { throw CocoaError(.fileNoSuchFile) }
    defer { Darwin.close(parent.descriptor) }
    let descriptor = parent.name.withCString {
      Darwin.openat(parent.descriptor, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    }
    guard descriptor >= 0 else { throw Self.failure(url.path) }
    var metadata = stat()
    guard Darwin.fstat(descriptor, &metadata) == 0,
      metadata.st_mode & S_IFMT == S_IFREG,
      metadata.st_nlink == 1
    else {
      Darwin.close(descriptor)
      throw CocoaError(.fileReadCorruptFile)
    }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  }

  package func read(_ url: URL, maximumByteCount: Int) throws -> Data {
    let handle = try openFileForReading(at: url)
    defer {
      do {
        try handle.close()
      } catch {
        // Descriptor cleanup is best-effort after reading.
      }
    }
    let descriptor = handle.fileDescriptor
    var metadata = stat()
    guard Darwin.fstat(descriptor, &metadata) == 0,
      metadata.st_mode & S_IFMT == S_IFREG,
      metadata.st_nlink == 1,
      metadata.st_size >= 0, metadata.st_size <= Int64(maximumByteCount)
    else { throw CocoaError(.fileReadCorruptFile) }
    let data = try handle.read(upToCount: maximumByteCount + 1) ?? Data()
    guard data.count <= maximumByteCount else { throw CocoaError(.fileReadTooLarge) }
    return data
  }

  package func move(from source: URL, to destination: URL) throws {
    guard let sourceParent = try parent(of: source) else { throw CocoaError(.fileNoSuchFile) }
    defer { Darwin.close(sourceParent.descriptor) }
    guard let destinationParent = try parent(of: destination, create: true) else {
      throw CocoaError(.fileNoSuchFile)
    }
    defer { Darwin.close(destinationParent.descriptor) }
    guard
      try entryKind(in: sourceParent.descriptor, name: sourceParent.name, path: source.path) != nil,
      try entryKind(
        in: destinationParent.descriptor, name: destinationParent.name, path: destination.path)
        == nil
    else { throw CocoaError(.fileWriteFileExists) }
    // RENAME_EXCL prevents overwriting a racing destination. EXDEV fails
    // closed: copying/deleting across volumes is not a restore transaction.
    let result = sourceParent.name.withCString { sourceName in
      destinationParent.name.withCString { destinationName in
        Darwin.renameatx_np(
          sourceParent.descriptor, sourceName,
          destinationParent.descriptor, destinationName, UInt32(RENAME_EXCL))
      }
    }
    guard result == 0 else { throw Self.failure(destination.path) }
    _ = try entryKind(
      in: destinationParent.descriptor, name: destinationParent.name, path: destination.path)
  }

  package func validateMove(from source: URL, to destination: URL) throws {
    guard let sourceParent = try parent(of: source) else { throw CocoaError(.fileNoSuchFile) }
    defer { Darwin.close(sourceParent.descriptor) }
    let destinationLocation = try location(of: destination)
    guard
      let destinationDescriptor = try openDirectory(
        rootDescriptor: destinationLocation.descriptor,
        components: Array(destinationLocation.components.dropLast()), create: false,
        stopAtMissing: true)
    else { throw CocoaError(.fileNoSuchFile) }
    defer { Darwin.close(destinationDescriptor) }
    var sourceMetadata = stat()
    var destinationMetadata = stat()
    guard
      sourceParent.name.withCString({
        Darwin.fstatat(sourceParent.descriptor, $0, &sourceMetadata, AT_SYMLINK_NOFOLLOW)
      }) == 0, Darwin.fstat(destinationDescriptor, &destinationMetadata) == 0
    else { throw Self.failure(source.path) }
    guard sourceMetadata.st_dev == destinationMetadata.st_dev else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(EXDEV))
    }
  }

  package func remove(_ url: URL) throws {
    guard let parent = try parent(of: url, allowMissing: true) else { return }
    defer { Darwin.close(parent.descriptor) }
    guard try entryKind(in: parent.descriptor, name: parent.name, path: url.path) != nil else {
      return
    }
    try removeEntry(in: parent.descriptor, name: parent.name, path: url.path)
  }

  package func isEmptyDirectory(_ url: URL) throws -> Bool {
    let descriptor = try directory(at: url)
    defer { Darwin.close(descriptor) }
    return try children(in: descriptor).isEmpty
  }

  private func location(of url: URL) throws -> (descriptor: Int32, components: [String]) {
    let path = url.standardizedFileURL.pathComponents
    for anchor in anchors {
      let root = anchor.url.pathComponents
      guard path.count >= root.count, Array(path.prefix(root.count)) == root else { continue }
      let result = Array(path.dropFirst(root.count))
      guard result.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") })
      else { throw CocoaError(.fileReadInvalidFileName) }
      return (anchor.descriptor, anchor.prefix + result)
    }
    throw CocoaError(.fileReadInvalidFileName)
  }

  private func parent(
    of url: URL, create: Bool = false, allowMissing: Bool = false
  ) throws -> (descriptor: Int32, name: String)? {
    let location = try location(of: url)
    let components = location.components
    guard let name = components.last else { throw CocoaError(.fileReadInvalidFileName) }
    guard
      let descriptor = try openDirectory(
        rootDescriptor: location.descriptor, components: Array(components.dropLast()),
        create: create, allowMissing: allowMissing)
    else { return nil }
    return (descriptor, name)
  }

  private func directory(at url: URL, create: Bool = false) throws -> Int32 {
    let location = try location(of: url)
    guard
      let descriptor = try openDirectory(
        rootDescriptor: location.descriptor, components: location.components, create: create)
    else { throw CocoaError(.fileNoSuchFile) }
    return descriptor
  }

  private func openDirectory(
    rootDescriptor: Int32, components: [String], create: Bool, allowMissing: Bool = false,
    stopAtMissing: Bool = false
  ) throws -> Int32? {
    guard components.count <= Self.maximumTraversalDepth else {
      throw CocoaError(.fileReadInvalidFileName)
    }
    var descriptor = Darwin.fcntl(rootDescriptor, F_DUPFD_CLOEXEC, 0)
    guard descriptor >= 0 else { throw Self.failure(rootURL.path) }
    do {
      for component in components {
        if create {
          let result = component.withCString { Darwin.mkdirat(descriptor, $0, 0o700) }
          guard result == 0 || errno == EEXIST else { throw Self.failure(component) }
        }
        let next = component.withCString {
          Darwin.openat(descriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard next >= 0 else {
          if stopAtMissing, errno == ENOENT { return descriptor }
          if allowMissing, errno == ENOENT {
            Darwin.close(descriptor)
            return nil
          }
          throw Self.failure(component)
        }
        Darwin.close(descriptor)
        descriptor = next
      }
      return descriptor
    } catch {
      Darwin.close(descriptor)
      throw error
    }
  }

  private func entryKind(
    in descriptor: Int32,
    name: String,
    path: String,
    allowHardlinkedFile: Bool = false
  ) throws -> Kind? {
    var metadata = stat()
    guard name.withCString({ Darwin.fstatat(descriptor, $0, &metadata, AT_SYMLINK_NOFOLLOW) }) == 0
    else {
      if errno == ENOENT { return nil }
      throw Self.failure(path)
    }
    var parentMetadata = stat()
    guard Darwin.fstat(descriptor, &parentMetadata) == 0 else { throw Self.failure(path) }
    guard metadata.st_dev == parentMetadata.st_dev else {
      throw NSError(domain: NSPOSIXErrorDomain, code: Int(EXDEV))
    }
    switch metadata.st_mode & S_IFMT {
    case S_IFREG:
      guard allowHardlinkedFile || metadata.st_nlink == 1 else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return .file
    case S_IFDIR: return .directory
    default: throw CocoaError(.fileReadCorruptFile)
    }
  }

  private func children(in descriptor: Int32) throws -> [String] {
    let duplicate = Darwin.fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
    guard duplicate >= 0 else { throw Self.failure(rootURL.path) }
    guard let stream = Darwin.fdopendir(duplicate) else {
      Darwin.close(duplicate)
      throw Self.failure(rootURL.path)
    }
    defer { Darwin.closedir(stream) }
    var names = [String]()
    while true {
      errno = 0
      guard let entry = Darwin.readdir(stream) else {
        guard errno == 0 else { throw Self.failure(rootURL.path) }
        return names
      }
      let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
        bytes.baseAddress.map { String(cString: $0.assumingMemoryBound(to: CChar.self)) } ?? ""
      }
      if name != ".", name != ".." { names.append(name) }
    }
  }

  private func validateTree(_ descriptor: Int32, path: String, depth: Int = 0) throws {
    guard depth <= Self.maximumTraversalDepth else {
      throw CocoaError(.fileReadCorruptFile)
    }
    for name in try children(in: descriptor) {
      let childPath = path + "/" + name
      if try entryKind(in: descriptor, name: name, path: childPath) == .directory {
        let child = name.withCString {
          Darwin.openat(descriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard child >= 0 else { throw Self.failure(childPath) }
        defer { Darwin.close(child) }
        try validateTree(child, path: childPath, depth: depth + 1)
      }
    }
  }

  private func removeEntry(
    in descriptor: Int32,
    name: String,
    path: String,
    depth: Int = 0
  ) throws {
    guard depth <= Self.maximumTraversalDepth else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let kind = try entryKind(
      in: descriptor,
      name: name,
      path: path,
      allowHardlinkedFile: true
    )
    guard let kind else { return }
    if kind == .directory {
      let child = name.withCString {
        Darwin.openat(descriptor, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      }
      guard child >= 0 else { throw Self.failure(path) }
      defer { Darwin.close(child) }
      for entry in try children(in: child) {
        try removeEntry(in: child, name: entry, path: path + "/" + entry, depth: depth + 1)
      }
    }
    let flags = kind == .directory ? AT_REMOVEDIR : 0
    guard name.withCString({ Darwin.unlinkat(descriptor, $0, flags) }) == 0
    else { throw Self.failure(path) }
  }

  private static func failure(_ path: String) -> Error {
    NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path])
  }
}
