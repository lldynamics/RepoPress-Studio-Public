import Foundation
import PublishingCoreSupport
import PublishingGitCore

extension RepositoryRebaseSyncService {
  struct IndexEntry: Sendable {
    let mode: String
    let blobOID: String
  }

  func limitedFetch(branch: String, root: URL) throws {
    _ = try output(
      [
        "fetch", "--no-tags", "--recurse-submodules=no", "origin",
        "refs/heads/\(branch):refs/remotes/origin/\(branch)",
      ],
      root: root
    )
  }

  func makeFingerprint(
    context: RepositorySyncContext,
    head: String,
    remote: String,
    ahead: Int,
    behind: Int,
    rawStatus: String,
    stagedDiff: String,
    unstagedDiff: String,
    changes: [RepositoryRebaseSyncChange]
  ) -> String {
    let pieces = [
      context.commonDirectory, context.branch, context.upstream, context.originURL,
      head, remote, String(ahead), String(behind), rawStatus, stagedDiff, unstagedDiff,
      changes.map(\.id).joined(separator: "\u{1E}"),
    ]
    return Data(pieces.joined(separator: "\u{1D}").utf8).base64EncodedString()
  }

  func isSHA(_ value: String) -> Bool {
    [40, 64].contains(value.count) && value.allSatisfy { $0.isASCII && $0.isHexDigit }
  }

  func diagnostic(for result: GitCommandResult, arguments: [String]) -> String {
    var message = result.output.trimmedForPublishing
    if result.didTimeOut { message = "Git 命令超时。 " + message }
    if result.wasOutputTruncated { message = "Git 输出超过安全上限。 " + message }
    return "\(GitCommandRunner.redactedCommandDescription(arguments)): \(message)"
  }

  func output(
    _ arguments: [String],
    root: URL,
    preserveWhitespace: Bool = false
  ) throws -> String {
    let result = git.run(
      arguments,
      rootURL: root,
      preserveStandardOutputWhitespace: preserveWhitespace
    )
    guard result.terminationStatus == 0, !result.didTimeOut, !result.wasOutputTruncated else {
      throw RepositoryRebaseSyncError.gitFailed(
        command: GitCommandRunner.redactedCommandDescription(arguments),
        output: result.output
      )
    }
    return result.standardOutput
  }
}
