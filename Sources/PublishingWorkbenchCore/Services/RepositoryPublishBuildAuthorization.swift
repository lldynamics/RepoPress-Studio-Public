import CryptoKit
import Foundation
import PublishingCoreSupport
import PublishingDomainContracts
import os

#if canImport(Darwin)
  import Darwin
#endif

/// A content-only description of one build attempt. It never executes project code.
public struct RepositoryPublishBuildAuthorizationRequest: Hashable, Sendable, Identifiable {
  public let id: UUID
  public let profileID: UUID
  public let repositoryPath: String
  public let siteKind: SiteKind
  public let commands: [String]
  public let fingerprint: String

  /// Explicit consent produces a process-local capability, never a saved preference.
  public func authorize() -> RepositoryPublishBuildAuthorization {
    RepositoryPublishBuildAuthorization(fingerprint: fingerprint)
  }
}

public final class RepositoryPublishBuildAuthorization: Sendable {
  private let fingerprint: String
  private let consumed = OSAllocatedUnfairLock(initialState: false)

  fileprivate init(fingerprint: String) { self.fingerprint = fingerprint }

  func consume(for request: RepositoryPublishBuildAuthorizationRequest) -> Bool {
    consumed.withLock { isConsumed in
      guard !isConsumed else { return false }
      isConsumed = true
      return fingerprint == request.fingerprint && !Task.isCancelled
    }
  }
}

public enum RepositoryPublishBuildAuthorizationError: Error, LocalizedError, Sendable {
  case required(RepositoryPublishBuildAuthorizationRequest)
  case cancelled

  public var errorDescription: String? {
    switch self {
    case .required: CoreL10n.text("发布前构建需要单独确认执行仓库代码。")
    case .cancelled: CoreL10n.text("已取消发布前构建。")
    }
  }
}

public typealias RepositoryPublishBuildConsentHandler =
  @MainActor @Sendable (RepositoryPublishBuildAuthorizationRequest) async ->
  RepositoryPublishBuildAuthorization?

/// Copies only regular files, directories and internal links. Reads are anchored
/// to directory descriptors and streamed, so a substituted link cannot read a host file.
enum RepositoryPublishBuildSnapshotError: Error, Equatable {
  case unsafeInput
  case exceedsLimits
}

enum RepositoryPublishBuildSnapshot {
  static let maximumEntries = 1_000_000
  static let maximumFileBytes: Int64 = 512 * 1_024 * 1_024
  static let maximumTotalBytes: Int64 = 8 * 1_024 * 1_024 * 1_024
  static let maximumManifestBytes = 128 * 1_024 * 1_024

  private struct Entry: Codable {
    let path: String
    let kind: String
    let mode: UInt32
    let digest: String
  }

  static func copy(
    from root: URL, to destination: URL, allowedLinkRoot: URL? = nil,
    includeEntry: ((String) -> Bool)? = nil
  ) throws -> String {
    #if canImport(Darwin)
      let sourceRoot = root.standardizedFileURL.resolvingSymlinksInPath()
      let rootComponents = sourceRoot.pathComponents
      let descriptor = sourceRoot.path.withCString {
        Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      }
      guard descriptor >= 0 else { throw CocoaError(.fileReadNoPermission) }
      defer { Darwin.close(descriptor) }
      try FileManager.default.createDirectory(
        at: destination, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      var failed = false
      guard
        let enumerator = FileManager.default.enumerator(
          at: sourceRoot, includingPropertiesForKeys: [], options: [],
          errorHandler: { _, _ in
            failed = true
            return false
          })
      else {
        throw CocoaError(.fileReadNoPermission)
      }
      var entries: [Entry] = []
      var total: Int64 = 0
      var manifestBytes = 0
      for case let url as URL in enumerator {
        try Task.checkCancellation()
        guard entries.count < maximumEntries else {
          throw RepositoryPublishBuildSnapshotError.exceedsLimits
        }
        // Directory URLs may preserve a trailing slash while enumerated child
        // URLs do not. Components retain a strict descendant boundary without
        // depending on that textual representation or resolving the final link.
        let childComponents = url.standardizedFileURL.pathComponents
        guard childComponents.count > rootComponents.count,
          childComponents.prefix(rootComponents.count).elementsEqual(rootComponents)
        else { throw RepositoryPublishBuildSnapshotError.unsafeInput }
        let relative = childComponents.dropFirst(rootComponents.count).joined(separator: "/")
        if let includeEntry, !includeEntry(relative) {
          enumerator.skipDescendants()
          continue
        }
        manifestBytes += relative.utf8.count + 256
        guard manifestBytes <= maximumManifestBytes else {
          throw RepositoryPublishBuildSnapshotError.exceedsLimits
        }
        let components = relative.split(separator: "/", omittingEmptySubsequences: false).map(
          String.init)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else {
          throw RepositoryPublishBuildSnapshotError.unsafeInput
        }
        let parent = try openDirectory(components.dropLast(), under: descriptor)
        defer { Darwin.close(parent) }
        guard let name = components.last else { throw CocoaError(.fileReadNoPermission) }
        var metadata = stat()
        guard name.withCString({ Darwin.fstatat(parent, $0, &metadata, AT_SYMLINK_NOFOLLOW) }) == 0
        else {
          throw CocoaError(.fileReadNoPermission)
        }
        let target = destination.appendingPathComponent(relative)
        let mode = UInt32(metadata.st_mode & 0o777)
        switch metadata.st_mode & S_IFMT {
        case S_IFDIR:
          try FileManager.default.createDirectory(
            at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
          entries.append(Entry(path: relative, kind: "directory", mode: mode, digest: ""))
        case S_IFLNK:
          var bytes = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
          let capacity = bytes.count - 1
          let count = name.withCString { Darwin.readlinkat(parent, $0, &bytes, capacity) }
          guard count > 0, count < bytes.count - 1 else {
            throw RepositoryPublishBuildSnapshotError.unsafeInput
          }
          let link = String(
            decoding: bytes.prefix(count).map { UInt8(bitPattern: $0) }, as: UTF8.self)
          guard !link.hasPrefix("/") else { throw RepositoryPublishBuildSnapshotError.unsafeInput }
          manifestBytes += link.utf8.count
          guard manifestBytes <= maximumManifestBytes else {
            throw RepositoryPublishBuildSnapshotError.exceedsLimits
          }
          try FileManager.default.createSymbolicLink(atPath: target.path, withDestinationPath: link)
          entries.append(Entry(path: relative, kind: "link", mode: mode, digest: link))
        case S_IFREG:
          let file = name.withCString {
            Darwin.openat(parent, $0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
          }
          guard file >= 0 else { throw CocoaError(.fileReadNoPermission) }
          defer { Darwin.close(file) }
          var current = stat()
          guard Darwin.fstat(file, &current) == 0 else { throw CocoaError(.fileReadNoPermission) }
          guard current.st_mode & S_IFMT == S_IFREG else {
            throw RepositoryPublishBuildSnapshotError.unsafeInput
          }
          guard current.st_size >= 0, current.st_size <= maximumFileBytes else {
            throw RepositoryPublishBuildSnapshotError.exceedsLimits
          }
          let output = target.path.withCString {
            Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
          }
          guard output >= 0 else { throw CocoaError(.fileWriteNoPermission) }
          defer { Darwin.close(output) }
          var hash = SHA256()
          var size: Int64 = 0
          var buffer = [UInt8](repeating: 0, count: 64 * 1_024)
          while true {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes {
              Darwin.read(file, $0.baseAddress, $0.count)
            }
            if count == 0 { break }
            if count < 0 {
              if errno == EINTR { continue }
              throw CocoaError(.fileReadUnknown)
            }
            size += Int64(count)
            total += Int64(count)
            guard size <= maximumFileBytes, total <= maximumTotalBytes else {
              throw RepositoryPublishBuildSnapshotError.exceedsLimits
            }
            hash.update(data: Data(buffer.prefix(count)))
            var written = 0
            while written < count {
              let result = buffer.withUnsafeBytes { rawBuffer -> Int in
                guard let address = rawBuffer.baseAddress else { return -1 }
                return Darwin.write(output, address.advanced(by: written), count - written)
              }
              if result < 0 && errno == EINTR { continue }
              guard result > 0 else { throw CocoaError(.fileWriteUnknown) }
              written += result
            }
          }
          guard Darwin.fchmod(output, mode_t(current.st_mode & 0o777)) == 0 else {
            throw CocoaError(.fileWriteNoPermission)
          }
          entries.append(
            Entry(
              path: relative, kind: "file", mode: UInt32(current.st_mode & 0o777),
              digest: hex(Data(hash.finalize()))))
        default: throw RepositoryPublishBuildSnapshotError.unsafeInput
        }
      }
      guard !failed else { throw CocoaError(.fileReadNoPermission) }
      // Resolve links only after the complete private tree exists. Broken links,
      // loops and links outside the copy never reach a generator.
      let linkRoot = (allowedLinkRoot ?? destination).standardizedFileURL.resolvingSymlinksInPath()
      let linkRootComponents = linkRoot.pathComponents
      for entry in entries where entry.kind == "link" {
        let link = destination.appendingPathComponent(entry.path)
        let resolved = link.resolvingSymlinksInPath().standardizedFileURL
        let resolvedComponents = resolved.pathComponents
        guard resolvedComponents.count > linkRootComponents.count,
          resolvedComponents.prefix(linkRootComponents.count).elementsEqual(linkRootComponents),
          FileManager.default.fileExists(atPath: resolved.path)
        else { throw RepositoryPublishBuildSnapshotError.unsafeInput }
      }
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      var manifestDigest = SHA256()
      for entry in entries.sorted(by: { $0.path < $1.path }) {
        try Task.checkCancellation()
        manifestDigest.update(data: try encoder.encode(entry))
        manifestDigest.update(data: Data([0]))
      }
      return hex(Data(manifestDigest.finalize()))
    #else
      throw CocoaError(.featureUnsupported)
    #endif
  }

  #if canImport(Darwin)
    private static func openDirectory(_ components: ArraySlice<String>, under root: Int32) throws
      -> Int32
    {
      var current = Darwin.dup(root)
      guard current >= 0 else { throw CocoaError(.fileReadNoPermission) }
      for component in components {
        let next = component.withCString {
          Darwin.openat(current, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        Darwin.close(current)
        guard next >= 0 else { throw CocoaError(.fileReadNoPermission) }
        current = next
      }
      return current
    }
  #endif

  static func request(
    profile: SiteProfile, originalRoot: String, snapshotDigest: String,
    commands: [RepositoryPublishPreflightCommand], stagedRoot: URL, outputRoot: URL
  ) throws -> RepositoryPublishBuildAuthorizationRequest {
    func normalized(_ value: String) -> String {
      var result = value
      for (root, replacement) in [(stagedRoot.path, "<source>"), (outputRoot.path, "<output>")] {
        result = result.replacingOccurrences(of: root, with: replacement)
        // macOS public aliases refer to the same frozen directories. Some
        // project tests deliberately reject a literal /private/ path component.
        if root.hasPrefix("/private/tmp/") || root.hasPrefix("/private/var/") {
          result = result.replacingOccurrences(of: String(root.dropFirst(8)), with: replacement)
        }
      }
      return result
    }
    let commandDescriptions = commands.map { command in
      ([command.executablePath] + command.arguments).map {
        normalized($0)
      }.joined(separator: " ")
    }
    var material = [profile.id.uuidString, originalRoot, profile.siteKind.rawValue, snapshotDigest]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    for command in commands {
      let tool = URL(fileURLWithPath: command.executablePath).resolvingSymlinksInPath()
        .standardizedFileURL
      let arguments = command.arguments.map(normalized)
      let environment = command.environmentOverrides.mapValues(normalized)
      material += [
        command.stage.rawValue, command.executablePath, tool.path,
        normalized(command.workingDirectoryPath),
        String(decoding: try encoder.encode(arguments), as: UTF8.self),
        String(decoding: try encoder.encode(environment), as: UTF8.self),
        hex(try BoundedFileReader.sha256(at: tool, maximumByteCount: Int(maximumFileBytes))),
      ]
    }
    let fingerprint = hex(Data(SHA256.hash(data: try encoder.encode(material))))
    return RepositoryPublishBuildAuthorizationRequest(
      id: UUID(), profileID: profile.id, repositoryPath: originalRoot,
      siteKind: profile.siteKind, commands: commandDescriptions, fingerprint: fingerprint)
  }

  private static func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
  }
}
