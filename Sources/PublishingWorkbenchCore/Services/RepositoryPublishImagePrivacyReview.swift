import CryptoKit
import Foundation
import PublishingCoreSupport
import UniformTypeIdentifiers

/// Review only the image versions included in the confirmed publication. A
/// worktree replacement cannot stand in for an older blob in outgoing history.
enum RepositoryPublishImagePrivacyReview {
  static func diagnostics(
    rootPath: String, entries: [RepositoryWorktreePublishEntry],
    history: RepositoryWorktreePushRetrySnapshot?
  ) -> [RepositoryPublishSafetyDiagnostic] {
    var candidates: [String: Set<String>] = [:]
    func collect(_ entries: [RepositoryWorktreePublishEntry]) {
      for entry in entries where entry.kind != .deleted {
        let ext = (entry.path as NSString).pathExtension.lowercased()
        guard
          ImageFileSupport.supportedExtensions.contains(ext)
            || UTType(filenameExtension: ext)?.conforms(to: .image) == true
        else { continue }
        candidates[entry.path, default: []].insert(entry.blobOID ?? "")
      }
    }
    collect(entries)
    if let history {
      collect(history.entries)
      for commit in history.commitReviews { collect(commit.entries) }
    }
    guard !candidates.isEmpty else { return [] }

    let root = URL(fileURLWithPath: rootPath, isDirectory: true)
    let sanitizer = ImagePrivacySanitizingService()
    var remaining = 256 * 1_024 * 1_024
    var sensitive: [String] = []
    var unverified: [String] = []
    for path in candidates.keys.sorted() {
      // A historical version that is missing or differs from the worktree
      // remains explicitly unverified even if today's replacement is clean.
      guard remaining > 0, (path as NSString).pathExtension.lowercased() != "svg" else {
        unverified.append(path)
        continue
      }
      do {
        let data = try SafeFileReader.data(
          relativePath: path, under: root, maximumByteCount: min(remaining, 32 * 1_024 * 1_024))
        remaining -= data.count
        let versions = candidates[path] ?? []
        guard versions.contains(blobID(data, sha256: versions.first?.count == 64)) else {
          unverified.append(path)
          continue
        }
        let inspection = try sanitizer.inspect(data: data)
        if inspection.requiresSanitization { sensitive.append(path) }
        if inspection.frameCount != 1 || versions.count > 1 { unverified.append(path) }
      } catch {
        // Missing, unsafe, oversized and unreadable images all require review.
        unverified.append(path)
      }
    }
    let paths = Set(sensitive + unverified).sorted()
    guard !paths.isEmpty else { return [] }
    let sample = paths.prefix(5).joined(separator: "、") + (paths.count > 5 ? "…" : "")
    return [
      .init(
        code: .imagePrivacyMetadata, severity: .warning,
        title: CoreL10n.text("请复核待发布图片的隐私"),
        message: CoreL10n.format(
          "%d 个图片路径含可能泄露位置、设备或作者的元数据，%d 个路径有版本无法完整检查。请复核图片及待推送历史，发布不会自动清理。示例：%@",
          sensitive.count, unverified.count, sample),
        paths: paths)
    ]
  }

  /// Compare raw bytes without invoking a repository filter or persisting
  /// another copy. A filtered representation needs manual verification.
  private static func blobID(_ data: Data, sha256: Bool) -> String {
    let header = Data("blob \(data.count)\0".utf8)
    func digest<H: HashFunction>(_ algorithm: H.Type) -> String {
      var hash = H()
      hash.update(data: header)
      hash.update(data: data)
      return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    return sha256 ? digest(SHA256.self) : digest(Insecure.SHA1.self)
  }
}
