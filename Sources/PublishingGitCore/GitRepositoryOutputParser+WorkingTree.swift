extension GitRepositoryOutputParser {
  /// Parses `git status --porcelain=v1 --branch -z` output.
  ///
  /// Porcelain v1's NUL-delimited rename/copy record stores the destination
  /// in the status record and the source in the following field. Preserve
  /// those fields separately; the legacy display path is derived by the model.
  public func parsePorcelainV1Status(_ output: String) -> GitWorkingTreeParseResult {
    var branchStatus: RepositoryBranchStatus?
    var changedFiles: [RepositoryChangedFile] = []
    GitPorcelainStatusRecord.read(
      output, branch: { branchStatus = parseBranchStatusLine(String($0)) },
      invalid: { _ in },
      record: { record in
        changedFiles.append(
          RepositoryChangedFile(
            status: record.status,
            changedPath: record.sourcePath.map {
              .sourceAndDestination(source: $0, destination: record.path)
            } ?? .single(record.path),
            kind: changeKind(for: record.status), lineDiff: nil))
      })
    return GitWorkingTreeParseResult(
      branchStatus: branchStatus,
      changedFiles: changedFiles
    )
  }

  /// Parses `git diff --name-status` output, accepting both its regular text
  /// form and its NUL-delimited `-z` form.
  public func parseNameStatus(_ output: String) -> [RepositoryChangedFile] {
    if output.contains("\0") {
      return parseNULNameStatus(output)
    }

    return output.split(separator: "\n", omittingEmptySubsequences: false).compactMap {
      parseTextNameStatusRecord(String($0))
    }
  }

  /// Classifies a Git status while preserving the historical priority order.
  /// `??` is checked first, followed by added, modified, deleted, and renamed.
  /// Copy statuses intentionally remain `.other`.
  public func changeKind(for status: String) -> RepositoryChangeKind {
    if status == "??" { return .untracked }
    if status.contains("A") { return .added }
    if status.contains("M") { return .modified }
    if status.contains("D") { return .deleted }
    if status.contains("R") { return .renamed }
    return .other
  }
}

extension GitRepositoryOutputParser {
  fileprivate func parseNULNameStatus(_ output: String) -> [RepositoryChangedFile] {
    let fields = output.split(separator: "\0", omittingEmptySubsequences: false)
    var files: [RepositoryChangedFile] = []
    var index = 0

    while index < fields.count {
      let status = String(fields[index])
      index += 1
      guard !status.isEmpty else {
        continue
      }

      guard index < fields.count else {
        break
      }

      let sourceOrPath = String(fields[index])
      index += 1
      guard !sourceOrPath.isEmpty else {
        if isRenameOrCopyStatus(status), index < fields.count {
          index += 1
        }
        continue
      }

      if isRenameOrCopyStatus(status) {
        guard index < fields.count else {
          break
        }

        let destinationPath = String(fields[index])
        index += 1
        guard !destinationPath.isEmpty else {
          continue
        }

        files.append(
          RepositoryChangedFile(
            status: status,
            changedPath: .sourceAndDestination(
              source: sourceOrPath,
              destination: destinationPath
            ),
            kind: changeKind(for: status),
            lineDiff: nil
          )
        )
        continue
      }

      files.append(
        RepositoryChangedFile(
          status: status,
          changedPath: .single(sourceOrPath),
          kind: changeKind(for: status),
          lineDiff: nil
        )
      )
    }

    return files
  }

  fileprivate func parseTextNameStatusRecord(_ line: String) -> RepositoryChangedFile? {
    let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
      .map(String.init)
    guard let status = parts.first, !status.isEmpty, parts.count >= 2 else {
      return nil
    }

    if isRenameOrCopyStatus(status) {
      guard parts.count >= 3, !parts[1].isEmpty, !parts[2].isEmpty else {
        return nil
      }
      return RepositoryChangedFile(
        status: status,
        changedPath: .sourceAndDestination(source: parts[1], destination: parts[2]),
        kind: changeKind(for: status),
        lineDiff: nil
      )
    }

    guard !parts[1].isEmpty else {
      return nil
    }

    return RepositoryChangedFile(
      status: status,
      changedPath: .single(parts[1]),
      kind: changeKind(for: status),
      lineDiff: nil
    )
  }

  fileprivate func isRenameOrCopyStatus(_ status: String) -> Bool {
    status.contains("R") || status.contains("C")
  }
}

/// A porcelain v1 `-z` change record. Git's status columns and separator are
/// bytes; a filename may begin with a Unicode combining mark.
package struct GitPorcelainStatusRecord: Sendable {
  package let status: String
  package let path: String
  package let sourcePath: String?

  /// Mutating workflows must reject malformed machine output before proceeding.
  package static func parseChanges(
    _ output: String, invalidRepository: (String) -> any Error
  ) throws -> [Self] {
    var records: [Self] = []
    try read(
      output, branch: nil, invalid: { throw invalidRepository($0) },
      record: { records.append($0) })
    return records
  }

  fileprivate static func read(
    _ output: String, branch: ((Substring) -> Void)?, invalid: (String) throws -> Void,
    record: (Self) -> Void
  ) rethrows {
    guard !output.isEmpty else { return }
    var pieces = output.split(separator: "\0", omittingEmptySubsequences: false)
    if pieces.last?.isEmpty == true { pieces.removeLast() }
    var fields = pieces.makeIterator()
    while let field = fields.next() {
      if let branch, field.hasPrefix("## ") {
        branch(field)
        continue
      }
      let bytes = field.utf8
      guard bytes.count >= 4 else {
        try invalid("Git 状态记录不完整。")
        continue
      }
      guard bytes.dropFirst(2).first == 0x20, bytes.prefix(2).allSatisfy({ $0 < 0x80 }) else {
        try invalid("Git 状态记录格式无效。")
        continue
      }
      let status = String(decoding: bytes.prefix(2), as: UTF8.self)
      let path = String(decoding: bytes.dropFirst(3), as: UTF8.self)
      var sourcePath: String?
      if status.contains("R") || status.contains("C") {
        guard let source = fields.next(), !source.isEmpty else {
          try invalid("Git 重命名状态缺少源路径。")
          continue
        }
        sourcePath = String(source)
      }
      record(Self(status: status, path: path, sourcePath: sourcePath))
    }
  }
}
