import CryptoKit
import Darwin
import Foundation
import PublishingBackupCore
import PublishingCoreSupport

extension WorkspaceBackupService {
  func copyRegularFile(
    from sourceURL: URL,
    to destinationURL: URL,
    relativePath: String,
    component: WorkspaceBackupComponent,
    restoreFileSystem: WorkspaceRestoreFileSystem? = nil
  ) throws -> WorkspaceBackupFileRecord {
    if let restoreFileSystem {
      return try copyRestoreRegularFile(
        from: sourceURL, to: destinationURL, relativePath: relativePath,
        component: component, fileSystem: restoreFileSystem)
    }
    try Task.checkCancellation()
    try validateRelativePath(relativePath)
    let sourceValues = try sourceURL.resourceValues(
      forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
    )
    guard sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true else {
      throw WorkspaceBackupError.missingFile(relativePath)
    }
    let sourceSize = try fileSize(of: sourceURL, relativePath: relativePath)
    guard sourceSize <= limits.maximumSingleFileByteCount else {
      throw WorkspaceBackupError.fileTooLarge(
        path: relativePath,
        maximumByteCount: limits.maximumSingleFileByteCount
      )
    }
    try fileManager.createDirectory(
      at: destinationURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    guard !fileManager.fileExists(atPath: destinationURL.path) else {
      throw WorkspaceBackupError.invalidPath(relativePath)
    }
    do {
      guard fileManager.createFile(atPath: destinationURL.path, contents: nil) else {
        throw WorkspaceBackupError.stagingFailed("无法创建 \(relativePath)")
      }
      let input = try FileHandle(forReadingFrom: sourceURL)
      defer { try? input.close() }
      let output = try FileHandle(forWritingTo: destinationURL)
      defer { try? output.close() }
      var copiedByteCount: Int64 = 0
      while true {
        try Task.checkCancellation()
        let data = input.readData(ofLength: 1_048_576)
        if data.isEmpty { break }
        try output.write(contentsOf: data)
        copiedByteCount += Int64(data.count)
        guard copiedByteCount <= sourceSize,
          copiedByteCount <= limits.maximumSingleFileByteCount
        else { throw WorkspaceBackupError.fileSizeMismatch(relativePath) }
        fileCopyProgressHook(relativePath, copiedByteCount)
      }
      try Task.checkCancellation()
      try output.synchronize()
      let actualSize = try fileSize(of: destinationURL, relativePath: relativePath)
      let actualDigest = try sha256(of: destinationURL, relativePath: relativePath)
      guard actualSize == sourceSize else {
        throw WorkspaceBackupError.fileSizeMismatch(relativePath)
      }
      return WorkspaceBackupFileRecord(
        relativePath: relativePath,
        component: component,
        byteCount: actualSize,
        sha256: actualDigest
      )
    } catch {
      do {
        try fileManager.removeItem(at: destinationURL)
      } catch let cleanupError {
        throw WorkspaceBackupError.stagingFailed(
          "复制 \(relativePath) 失败：\(error.localizedDescription)；部分文件清理失败：\(cleanupError.localizedDescription)"
        )
      }
      throw error
    }
  }

  private func copyRestoreRegularFile(
    from sourceURL: URL, to destinationURL: URL, relativePath: String,
    component: WorkspaceBackupComponent, fileSystem: WorkspaceRestoreFileSystem
  ) throws -> WorkspaceBackupFileRecord {
    try validateRelativePath(relativePath)
    let input = try fileSystem.openFileForReading(at: sourceURL)
    defer { try? input.close() }
    let descriptor = input.fileDescriptor
    var metadata = stat()
    guard Darwin.fstat(descriptor, &metadata) == 0,
      metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size >= 0,
      metadata.st_size <= limits.maximumSingleFileByteCount
    else { throw WorkspaceBackupError.invalidPath(relativePath) }
    let output = try fileSystem.createFile(at: destinationURL)
    defer { try? output.close() }
    do {
      var copied: Int64 = 0
      while true {
        try Task.checkCancellation()
        let data = try input.read(upToCount: 1_048_576) ?? Data()
        if data.isEmpty { break }
        copied += Int64(data.count)
        guard copied <= metadata.st_size else {
          throw WorkspaceBackupError.fileSizeMismatch(relativePath)
        }
        try output.write(contentsOf: data)
        fileCopyProgressHook(relativePath, copied)
      }
      guard copied == metadata.st_size, try output.seekToEnd() == UInt64(copied) else {
        throw WorkspaceBackupError.fileSizeMismatch(relativePath)
      }
      try output.synchronize()
      try output.seek(toOffset: 0)
      var hasher = SHA256()
      var hashed: Int64 = 0
      while true {
        try Task.checkCancellation()
        let data = try output.read(upToCount: 1_048_576) ?? Data()
        if data.isEmpty { break }
        hashed += Int64(data.count)
        guard hashed <= copied else { throw WorkspaceBackupError.fileSizeMismatch(relativePath) }
        hasher.update(data: data)
      }
      guard hashed == copied else { throw WorkspaceBackupError.fileSizeMismatch(relativePath) }
      return WorkspaceBackupFileRecord(
        relativePath: relativePath, component: component, byteCount: copied,
        sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined())
    } catch {
      try fileSystem.remove(destinationURL)
      throw error
    }
  }

  func fileSize(of url: URL, relativePath: String) throws -> Int64 {
    let attributes: [FileAttributeKey: Any]
    do {
      attributes = try fileManager.attributesOfItem(atPath: url.path)
    } catch {
      throw WorkspaceBackupError.missingFile(relativePath)
    }
    guard let number = attributes[.size] as? NSNumber else {
      throw WorkspaceBackupError.invalidPath(relativePath)
    }
    return number.int64Value
  }

  func sha256(of url: URL, relativePath: String) throws -> String {
    let handle: FileHandle
    do {
      handle = try FileHandle(forReadingFrom: url)
    } catch {
      throw WorkspaceBackupError.missingFile(relativePath)
    }
    defer { try? handle.close() }
    var hasher = SHA256()
    var totalByteCount: Int64 = 0
    while true {
      try Task.checkCancellation()
      let data = handle.readData(ofLength: 1_048_576)
      if data.isEmpty { break }
      totalByteCount += Int64(data.count)
      guard totalByteCount <= limits.maximumSingleFileByteCount else {
        throw WorkspaceBackupError.fileTooLarge(
          path: relativePath,
          maximumByteCount: limits.maximumSingleFileByteCount
        )
      }
      hasher.update(data: data)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  func boundedData(
    at url: URL,
    maximumByteCount: Int,
    relativePath: String
  ) throws -> Data {
    try Task.checkCancellation()
    do {
      return try BoundedFileReader.data(
        relativePath: url.lastPathComponent,
        under: url.deletingLastPathComponent(),
        maximumByteCount: maximumByteCount
      )
    } catch BoundedFileReadError.exceedsByteLimit {
      throw WorkspaceBackupError.fileTooLarge(
        path: relativePath,
        maximumByteCount: Int64(maximumByteCount)
      )
    } catch {
      throw WorkspaceBackupError.missingFile(relativePath)
    }
  }

  func validateFileLimits(_ records: [WorkspaceBackupFileRecord]) throws -> Int64 {
    guard records.count <= limits.maximumFileCount else {
      throw WorkspaceBackupError.tooManyFiles(maximumCount: limits.maximumFileCount)
    }
    var totalByteCount: Int64 = 0
    for record in records {
      try Task.checkCancellation()
      guard record.byteCount >= 0,
        record.byteCount <= limits.maximumSingleFileByteCount
      else {
        throw WorkspaceBackupError.fileTooLarge(
          path: record.relativePath,
          maximumByteCount: limits.maximumSingleFileByteCount
        )
      }
      let addition = totalByteCount.addingReportingOverflow(record.byteCount)
      guard !addition.overflow,
        addition.partialValue <= limits.maximumTotalByteCount
      else {
        throw WorkspaceBackupError.backupTooLarge(
          maximumByteCount: limits.maximumTotalByteCount
        )
      }
      totalByteCount = addition.partialValue
    }
    return totalByteCount
  }

  func encodeManifest(
    _ manifest: WorkspaceBackupManifest,
    to url: URL,
    restoreFileSystem: WorkspaceRestoreFileSystem? = nil
  ) throws {
    try Task.checkCancellation()
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(manifest)
    if let restoreFileSystem {
      try restoreFileSystem.write(data, to: url)
    } else {
      try data.write(to: url, options: .atomic)
    }
  }

  func encodedWorkbenchSnapshot(_ snapshot: WorkbenchSnapshot) throws -> Data {
    try Task.checkCancellation()
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(snapshot)
  }

  func normalizedPackageURL(_ url: URL) -> URL {
    guard url.pathExtension.lowercased() == "psworkspacebackup" else {
      return url.appendingPathExtension("psworkspacebackup")
    }
    return url
  }

  func safeFilename(_ raw: String, fallback: String) -> String {
    let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
      .union(.controlCharacters)
    let sanitized =
      raw
      .components(separatedBy: forbidden)
      .joined(separator: "-")
      .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    let truncated = truncatedUTF8Prefix(sanitized.nilIfEmpty ?? fallback, maximumBytes: 180)
    return truncated.nilIfEmpty ?? truncatedUTF8Prefix(fallback, maximumBytes: 180)
  }

  private func truncatedUTF8Prefix(_ value: String, maximumBytes: Int) -> String {
    var byteCount = 0
    var scalars = String.UnicodeScalarView()
    for scalar in value.unicodeScalars {
      let scalarBytes = scalar.utf8.count
      guard byteCount + scalarBytes <= maximumBytes else { break }
      scalars.append(scalar)
      byteCount += scalarBytes
    }
    return String(scalars)
  }

  func replaceRestorePackage(
    from source: URL, to destination: URL, fileSystem fs: WorkspaceRestoreFileSystem
  ) throws {
    try Task.checkCancellation()
    guard try fs.validate(source, expecting: .directory, recursive: true) else {
      throw CocoaError(.fileNoSuchFile)
    }
    guard try fs.validate(destination, expecting: .directory, recursive: true) else {
      try fs.move(from: source, to: destination)
      return
    }
    let displaced = destination.deletingLastPathComponent().appendingPathComponent(
      ".\(destination.lastPathComponent).replaced-\(UUID().uuidString)")
    try fs.validateMove(from: source, to: destination)
    try fs.move(from: destination, to: displaced)
    do {
      try Task.checkCancellation()
      try fs.move(from: source, to: destination)
    } catch let publicationError {
      // Restore only our own displaced entry, and never overwrite a racing
      // replacement. An ambiguous destination leaves the recovery copy intact.
      do {
        guard try fs.kind(at: destination) == nil else { throw CocoaError(.fileWriteFileExists) }
        try fs.move(from: displaced, to: destination)
      } catch let rollbackError {
        throw WorkspaceBackupError.replacementRollbackFailed(
          path: displaced.path,
          reason: "\(publicationError.localizedDescription)；\(rollbackError.localizedDescription)")
      }
      throw publicationError
    }
    do { try fs.remove(displaced) } catch {
      throw WorkspaceBackupError.replacementCleanupFailed(
        path: displaced.path, reason: error.localizedDescription)
    }
  }

  func replaceItem(at destinationURL: URL, withItemAt sourceURL: URL) throws {
    try Task.checkCancellation()
    guard !fileManager.fileExists(atPath: destinationURL.path) else {
      let displacedURL = destinationURL.deletingLastPathComponent().appendingPathComponent(
        ".\(destinationURL.lastPathComponent).replaced-\(UUID().uuidString)",
        isDirectory: true
      )
      try fileManager.moveItem(at: destinationURL, to: displacedURL)
      do {
        try Task.checkCancellation()
        try fileManager.moveItem(at: sourceURL, to: destinationURL)
        do {
          try fileManager.removeItem(at: displacedURL)
        } catch let cleanupError {
          throw WorkspaceBackupError.replacementCleanupFailed(
            path: displacedURL.path,
            reason: cleanupError.localizedDescription
          )
        }
      } catch {
        if !fileManager.fileExists(atPath: destinationURL.path) {
          do {
            try fileManager.moveItem(at: displacedURL, to: destinationURL)
          } catch let rollbackError {
            throw WorkspaceBackupError.replacementRollbackFailed(
              path: displacedURL.path,
              reason: "\(error.localizedDescription)；\(rollbackError.localizedDescription)"
            )
          }
        }
        throw error
      }
      return
    }
    try Task.checkCancellation()
    try fileManager.moveItem(at: sourceURL, to: destinationURL)
  }
}
