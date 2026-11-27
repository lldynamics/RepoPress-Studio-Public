import Darwin
import Foundation

/// Bounded filesystem staging and symlink confinement checks for Quartz 4 previews.
enum QuartzStaticPreviewStaging {
  struct CopyLimits: Sendable {
    var maximumDirectoryCount = QuartzStaticPreviewRunner.maximumDirectoryCount
    var maximumEntryCount = QuartzStaticPreviewRunner.maximumEntryCount
    var maximumFileCount = QuartzStaticPreviewRunner.maximumFileCount
    var maximumCopiedBytes = QuartzStaticPreviewRunner.maximumCopiedBytes
    var minimumFreeDiskBytes = QuartzStaticPreviewRunner.minimumFreeDiskBytes
    var diskCheckChunkBytes: Int64 = 16 * 1_024 * 1_024
  }

  static func copyRepository(
    from source: URL,
    to destination: URL,
    workspace: URL,
    timeoutSeconds: TimeInterval,
    limits: CopyLimits = CopyLimits(),
    checkNotStopped: () throws -> Void
  ) throws {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    var visitedDirectories = 0
    var visitedEntries = 0
    var copiedFiles = 0
    var copiedBytes: Int64 = 0
    var copyBuffer = [UInt8](repeating: 0, count: 64 * 1_024)
    var cachedFreeBytes = availableDiskSpace(at: workspace)
    var copiedSinceDiskCheck: Int64 = 0

    func checkBudget() throws {
      try checkNotStopped()
      if Date() >= deadline {
        throw QuartzStaticPreviewError.copyLimitExceeded(
          "Quartz preview copy exceeded its \(Int(timeoutSeconds)) second limit"
        )
      }
    }

    func ensureDiskHeadroom(for fileSize: Int64) throws {
      let required = fileSize + limits.minimumFreeDiskBytes
      if let free = cachedFreeBytes,
        free - copiedSinceDiskCheck >= required,
        copiedSinceDiskCheck < limits.diskCheckChunkBytes
      {
        return
      }
      cachedFreeBytes = availableDiskSpace(at: workspace)
      copiedSinceDiskCheck = 0
      if let free = cachedFreeBytes, free < required {
        throw QuartzStaticPreviewError.copyLimitExceeded(
          "Quartz preview copy would exhaust available disk space"
        )
      }
    }

    func copyDirectory(from currentSource: URL, to currentDestination: URL) throws {
      try checkBudget()
      visitedDirectories += 1
      if visitedDirectories > limits.maximumDirectoryCount {
        throw QuartzStaticPreviewError.copyLimitExceeded(
          "Quartz preview copy exceeded its directory limit"
        )
      }
      try FileManager.default.createDirectory(
        at: currentDestination, withIntermediateDirectories: false
      )
      let names = try FileManager.default.contentsOfDirectory(atPath: currentSource.path)
      visitedEntries += names.count
      if visitedEntries > limits.maximumEntryCount {
        throw QuartzStaticPreviewError.copyLimitExceeded(
          "Quartz preview copy exceeded its entry limit"
        )
      }
      for name in names {
        try checkBudget()
        if currentSource.standardizedFileURL == source.standardizedFileURL, name == ".git" {
          continue
        }
        let origin = currentSource.appendingPathComponent(name)
        let target = currentDestination.appendingPathComponent(name)
        var info = stat()
        guard Darwin.lstat(origin.path, &info) == 0 else { throw Self.copyIOError(name) }
        switch info.st_mode & S_IFMT {
        case S_IFLNK:
          let linkTarget = try FileManager.default.destinationOfSymbolicLink(atPath: origin.path)
          try FileManager.default.createSymbolicLink(
            atPath: target.path, withDestinationPath: linkTarget
          )
        case S_IFDIR:
          try copyDirectory(from: origin, to: target)
        case S_IFREG:
          copiedFiles += 1
          let fileSize = Int64(info.st_size)
          let addedBytes = copiedBytes.addingReportingOverflow(fileSize)
          if copiedFiles > limits.maximumFileCount
            || addedBytes.overflow
            || addedBytes.partialValue > limits.maximumCopiedBytes
          {
            throw QuartzStaticPreviewError.copyLimitExceeded(
              "Quartz preview copy exceeded its file or 2 GiB size limit"
            )
          }
          try ensureDiskHeadroom(for: fileSize)
          let written = try copyRegularFile(
            from: origin,
            to: target,
            buffer: &copyBuffer,
            maximumBytes: limits.maximumCopiedBytes - copiedBytes,
            checkBudget: checkBudget
          )
          copiedBytes += written
          copiedSinceDiskCheck += written
        default:
          throw QuartzStaticPreviewError.copyLimitExceeded(
            "Quartz preview copy contains a non-regular file"
          )
        }
      }
    }

    try copyDirectory(from: source, to: destination)
  }

  static func rejectEscapingLinks(in root: URL, checkNotStopped: () throws -> Void) throws {
    let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
    var pending = [resolvedRoot]
    while let directory = pending.popLast() {
      try checkNotStopped()
      for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
        let candidate = directory.appendingPathComponent(name)
        var info = stat()
        guard Darwin.lstat(candidate.path, &info) == 0 else { continue }
        switch info.st_mode & S_IFMT {
        case S_IFLNK:
          if !(try isSymlinkContained(candidate, within: resolvedRoot)) {
            throw QuartzStaticPreviewError.escapingSymbolicLink(
              "Quartz preview copy contains an escaping symbolic link"
            )
          }
        case S_IFDIR:
          pending.append(candidate)
        default:
          break
        }
      }
    }
  }

  private static func isSymlinkContained(_ symlinkURL: URL, within resolvedRoot: URL) throws
    -> Bool
  {
    var currentLink = symlinkURL
    for _ in 0..<40 {
      let linkDestination = try FileManager.default.destinationOfSymbolicLink(
        atPath: currentLink.path
      )
      let rawTarget =
        linkDestination.hasPrefix("/")
        ? URL(fileURLWithPath: linkDestination)
        : URL(fileURLWithPath: linkDestination, relativeTo: currentLink.deletingLastPathComponent())
      let canonicalTarget = canonicalizedTargetPath(for: rawTarget)
      guard QuartzLoopbackStaticHTTPServer.isContained(canonicalTarget, within: resolvedRoot) else {
        return false
      }
      var info = stat()
      guard Darwin.lstat(canonicalTarget.path, &info) == 0 else {
        return true
      }
      guard (info.st_mode & S_IFMT) == S_IFLNK else {
        return true
      }
      currentLink = canonicalTarget
    }
    return false
  }

  private static func canonicalizedTargetPath(for targetURL: URL) -> URL {
    var current = targetURL.standardizedFileURL
    var tail: [String] = []
    var info = stat()
    while current.path != "/", Darwin.lstat(current.path, &info) != 0 {
      tail.append(current.lastPathComponent)
      current.deleteLastPathComponent()
    }
    var resolved = current.resolvingSymlinksInPath().standardizedFileURL
    for component in tail.reversed() {
      resolved.appendPathComponent(component)
    }
    return resolved.standardizedFileURL
  }

  static func isRegularFile(_ url: URL) -> Bool {
    var info = stat()
    guard Darwin.lstat(url.path, &info) == 0 else { return false }
    return (info.st_mode & S_IFMT) == S_IFREG
  }

  static func copyRegularFile(
    from origin: URL,
    to target: URL,
    buffer: inout [UInt8],
    maximumBytes: Int64 = QuartzStaticPreviewRunner.maximumCopiedBytes,
    checkBudget: () throws -> Void
  ) throws -> Int64 {
    let sourceFD = Darwin.open(origin.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard sourceFD >= 0 else {
      throw QuartzStaticPreviewError.copyLimitExceeded("Could not open source file for copy")
    }
    defer { Darwin.close(sourceFD) }
    var info = stat()
    guard Darwin.fstat(sourceFD, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
      throw QuartzStaticPreviewError.copyLimitExceeded(
        "Quartz preview copy contains a non-regular file"
      )
    }
    let destFD = Darwin.open(
      target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, info.st_mode & 0o777
    )
    guard destFD >= 0 else {
      throw QuartzStaticPreviewError.copyLimitExceeded("Could not create staged file")
    }
    defer { Darwin.close(destFD) }
    var totalWritten: Int64 = 0
    while true {
      try checkBudget()
      let bytesRead = Darwin.read(sourceFD, &buffer, buffer.count)
      if bytesRead < 0, errno == EINTR { continue }
      guard bytesRead >= 0 else { throw Self.copyIOError("Read failure during Quartz copy") }
      if bytesRead == 0 { break }
      let nextTotal = totalWritten.addingReportingOverflow(Int64(bytesRead))
      guard !nextTotal.overflow, nextTotal.partialValue <= maximumBytes else {
        throw QuartzStaticPreviewError.copyLimitExceeded(
          "Quartz preview copy exceeded its file or 2 GiB size limit"
        )
      }
      var written = 0
      while written < bytesRead {
        let count = buffer.withUnsafeBytes { raw -> Int in
          guard let base = raw.baseAddress else { return -1 }
          return Darwin.write(destFD, base.advanced(by: written), bytesRead - written)
        }
        if count < 0, errno == EINTR { continue }
        guard count >= 0 else { throw Self.copyIOError("Write failure during Quartz copy") }
        written += count
      }
      totalWritten += Int64(bytesRead)
    }
    return totalWritten
  }

  static func copyIOError(_ message: String) -> QuartzStaticPreviewError {
    .copyLimitExceeded(message)
  }

  private static func availableDiskSpace(at url: URL) -> Int64? {
    do {
      return try url.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        .volumeAvailableCapacity.map(Int64.init)
    } catch { return nil }
  }
}
