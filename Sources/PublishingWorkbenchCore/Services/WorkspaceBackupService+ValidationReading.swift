import CryptoKit
import Darwin
import Foundation
import PublishingBackupCore
import PublishingKnowledgeCore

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
    } catch let error as CocoaError
      where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile
    {
      throw WorkspaceBackupError.missingFile(record.relativePath)
    } catch let error as POSIXError where error.code == .ENOENT {
      throw WorkspaceBackupError.missingFile(record.relativePath)
    } catch let error as CocoaError where error.code == .fileReadCorruptFile {
      throw WorkspaceBackupError.invalidPath(record.relativePath)
    } catch let error as POSIXError where error.code == .ELOOP || error.code == .ENOTDIR {
      throw WorkspaceBackupError.invalidPath(record.relativePath)
    } catch {
      throw WorkspaceBackupError.sourceUnavailable(
        "\(record.relativePath) — \(error.localizedDescription)")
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

  static func manifestContentFingerprint(at packageURL: URL) -> String? {
    let manifestURL = packageURL.appendingPathComponent(WorkspaceBackupService.manifestFileName)
    let data: Data
    do {
      data = try BoundedFileReader.data(
        at: manifestURL, maximumByteCount: WorkspaceBackupService.Limits().maximumManifestByteCount)
    } catch { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let manifest = try? decoder.decode(WorkspaceBackupManifest.self, from: data) else {
      return nil
    }
    let description =
      manifest.files.sorted { $0.relativePath < $1.relativePath }
      .map { record in
        let normalized = normalizedFingerprintContent(
          for: record,
          packageURL: packageURL
        )
        return [
          record.relativePath, record.component.rawValue, String(normalized.byteCount),
          normalized.sha256,
        ].joined(separator: "|")
      }
      .joined(separator: "\n")
      + "\n" + (manifest.selectedCategories ?? []).map(\.rawValue).sorted().joined(separator: ",")
    return SHA256.hash(data: Data(description.utf8))
      .map { String(format: "%02x", $0) }.joined()
  }

  private static func normalizedFingerprintContent(
    for record: WorkspaceBackupFileRecord,
    packageURL: URL
  ) -> (byteCount: Int64, sha256: String) {
    let fileURL = packageURL.appendingPathComponent(record.relativePath)
    let normalizedData: Data?
    switch record.relativePath {
    case WorkspaceBackupService.operationHistoryRelativePath:
      normalizedData = normalizedOperationHistoryData(at: fileURL)
    case "\(WorkspaceBackupService.knowledgePackageName)/manifest.json":
      normalizedData = normalizedKnowledgeManifestData(at: fileURL)
    default:
      normalizedData = nil
    }
    guard let normalizedData else {
      return (record.byteCount, record.sha256)
    }
    let digest = SHA256.hash(data: normalizedData)
      .map { String(format: "%02x", $0) }.joined()
    return (Int64(normalizedData.count), digest)
  }

  private static func normalizedOperationHistoryData(at fileURL: URL) -> Data? {
    let data: Data
    do {
      data = try BoundedFileReader.data(
        at: fileURL, maximumByteCount: WorkbenchOperationLedgerPersistence.maximumLedgerByteCount)
    } catch { return nil }
    guard var document = try? WorkbenchOperationLedgerPersistence.decodedDocument(from: data)
    else { return nil }
    document.records.removeAll {
      $0.kind == .workspaceBackupCreated && $0.actor == .background
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return try? encoder.encode(document)
  }

  private static func normalizedKnowledgeManifestData(at fileURL: URL) -> Data? {
    let data: Data
    do {
      data = try BoundedFileReader.data(
        at: fileURL, maximumByteCount: WorkspaceBackupService.Limits().maximumManifestByteCount)
    } catch { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard var manifest = try? decoder.decode(KnowledgeLibraryBackupManifest.self, from: data)
    else { return nil }
    manifest.createdAt = Date(timeIntervalSince1970: 0)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return try? encoder.encode(manifest)
  }
}
