import CryptoKit
import Darwin
import Foundation
import PublishingBackupCore

extension WorkspaceBackupService {
  /// Hash from one no-follow descriptor, charging every path occurrence.
  /// A one-byte EOF probe detects growth without hashing beyond either budget.
  func validateBackupPayload(
    _ record: WorkspaceBackupFileRecord,
    under packageURL: URL,
    fileSystem: WorkspaceRestoreFileSystem,
    remainingByteCount: inout Int64,
    didRead: (Int64) throws -> Void = { _ in }
  ) throws {
    try Task.checkCancellation()
    try validateRelativePath(record.relativePath)
    guard record.byteCount >= 0, record.byteCount <= limits.maximumSingleFileByteCount else {
      throw WorkspaceBackupError.fileTooLarge(
        path: record.relativePath, maximumByteCount: limits.maximumSingleFileByteCount)
    }
    guard record.byteCount <= remainingByteCount else {
      throw WorkspaceBackupError.backupTooLarge(maximumByteCount: limits.maximumTotalByteCount)
    }
    let input: FileHandle
    do {
      input = try fileSystem.openFileForReading(
        at: packageURL.appendingPathComponent(record.relativePath))
    } catch {
      throw WorkspaceBackupError.missingFile(record.relativePath)
    }
    defer { try? input.close() }
    var metadata = stat()
    guard Darwin.fstat(input.fileDescriptor, &metadata) == 0,
      metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size >= 0
    else { throw WorkspaceBackupError.invalidPath(record.relativePath) }
    guard metadata.st_size <= limits.maximumSingleFileByteCount else {
      throw WorkspaceBackupError.fileTooLarge(
        path: record.relativePath, maximumByteCount: limits.maximumSingleFileByteCount)
    }
    guard metadata.st_size == record.byteCount else {
      throw WorkspaceBackupError.fileSizeMismatch(record.relativePath)
    }

    var hasher = SHA256()
    var readByteCount: Int64 = 0
    while true {
      try Task.checkCancellation()
      let allowance = min(record.byteCount - readByteCount, remainingByteCount)
      let requestCount = Int(max(1, min(1_048_576, allowance)))
      let data = try input.read(upToCount: requestCount) ?? Data()
      if data.isEmpty { break }
      let count = Int64(data.count)
      guard count <= record.byteCount - readByteCount else {
        throw WorkspaceBackupError.fileSizeMismatch(record.relativePath)
      }
      guard count <= remainingByteCount else {
        throw WorkspaceBackupError.backupTooLarge(maximumByteCount: limits.maximumTotalByteCount)
      }
      remainingByteCount -= count
      readByteCount += count
      hasher.update(data: data)
      try didRead(readByteCount)
    }
    guard readByteCount == record.byteCount else {
      throw WorkspaceBackupError.fileSizeMismatch(record.relativePath)
    }
    let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    guard digest == record.sha256.lowercased() else {
      throw WorkspaceBackupError.checksumMismatch(record.relativePath)
    }
  }
}
