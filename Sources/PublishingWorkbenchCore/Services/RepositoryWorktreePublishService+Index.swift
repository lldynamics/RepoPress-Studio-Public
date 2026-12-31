import Foundation
import PublishingGitCore

/// Verify the isolated staging index against the frozen review and original worktree.
extension RepositoryWorktreePublishService {
  private struct StagedEntry: Sendable {
    let mode: String
    let blobOID: String
    let stage: String
    let path: String
  }

  func stagedIndexMatches(
    _ snapshot: RepositoryWorktreePublishSnapshot,
    root: URL,
    indexURL: URL
  ) throws -> Bool {
    let stagedPathOutput = try output(
      ["diff", "--cached", "--name-only", "--no-renames", "-z", "HEAD", "--"],
      root: root,
      indexURL: indexURL
    )
    let stagedPaths = Set(
      stagedPathOutput.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
    )
    guard stagedPaths == Set(snapshot.paths) else { return false }

    for entry in snapshot.entries {
      let stageOutput = try output(
        ["ls-files", "--stage", "-z", "--", entry.path],
        root: root,
        indexURL: indexURL
      )
      let stagedEntries = parseStagedEntries(stageOutput)
      if entry.kind == .deleted {
        guard stagedEntries.isEmpty else { return false }
      } else {
        guard stagedEntries.count == 1,
          let staged = stagedEntries.first,
          staged.stage == "0",
          staged.path == entry.path,
          staged.mode == entry.mode,
          staged.blobOID == entry.blobOID
        else {
          return false
        }
      }
      if let sourcePath = entry.sourcePath, sourcePath != entry.path {
        let sourceStage = try output(
          ["ls-files", "--stage", "-z", "--", sourcePath],
          root: root,
          indexURL: indexURL
        )
        guard sourceStage.isEmpty else { return false }
      }
    }
    return true
  }

  func worktreeHasNoChangesBeyondIndex(
    root: URL, indexURL: URL, pathScope: [String]?
  ) throws -> Bool {
    let diffArguments = ["diff", "--quiet", "--"] + pathspecs(for: pathScope)
    let diff = git.run(
      diffArguments,
      rootURL: root,
      environmentOverrides: ["GIT_INDEX_FILE": indexURL.path]
    )
    guard diff.terminationStatus == 0 || diff.terminationStatus == 1 else {
      throw gitFailure(arguments: diffArguments, result: diff)
    }
    guard diff.terminationStatus == 0 else { return false }
    let untracked = try output(
      ["ls-files", "--others", "--exclude-standard", "-z", "--"] + pathspecs(for: pathScope),
      root: root,
      indexURL: indexURL
    )
    return untracked.isEmpty
  }

  func indexFingerprint(root: URL) throws -> String {
    try output(["ls-files", "--stage", "-z"], root: root)
  }

  func trackedMode(path: String, root: URL) throws -> String? {
    parseStagedEntries(
      try output(["ls-files", "--stage", "-z", "--", path], root: root)
    ).first(where: { $0.stage == "0" && $0.path == path })?.mode
  }

  private func parseStagedEntries(_ text: String) -> [StagedEntry] {
    text.split(separator: "\0", omittingEmptySubsequences: true).compactMap { record in
      guard let tabIndex = record.firstIndex(of: "\t") else { return nil }
      let metadata = record[..<tabIndex].split(separator: " ")
      guard metadata.count == 3 else { return nil }
      return StagedEntry(
        mode: String(metadata[0]),
        blobOID: String(metadata[1]),
        stage: String(metadata[2]),
        path: String(record[record.index(after: tabIndex)...])
      )
    }
  }
}
