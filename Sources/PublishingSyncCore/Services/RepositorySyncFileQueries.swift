import Foundation

/// One short-lived reader per inspection. Never reuse a result across the
/// review, apply, recovery or post-merge verification boundaries.
struct RepositorySyncFileQueries {
  struct Entry {
    let mode: String
    let blobOID: String
  }

  enum Listing {
    case tree(String)
    case index
  }

  let output: ([String]) throws -> String
  let invalidLocal: ([String]) -> any Error

  static func isObjectID(_ value: String) -> Bool {
    [40, 64].contains(value.utf8.count) && value.allSatisfy { $0.isASCII && $0.isHexDigit }
  }

  // Bound both argv and the expected NUL-delimited reply. The command
  // runner additionally rejects truncated output before any parsing.
  private func eachBatch(
    _ paths: [String], invalid: ([String]) -> any Error, _ read: ([String]) throws -> Void
  ) throws {
    var seen = Set<String>()
    var batch: [String] = []
    var bytes = 0
    for path in paths {
      let cost = path.utf8.count + 1
      guard cost <= 32 * 1024 else { throw invalid([path]) }
      // Swift keys fold canonical equivalents. Never share one Git entry
      // between different byte sequences, even across batch boundaries.
      let (inserted, previous) = seen.insert(path)
      guard inserted else {
        guard previous.utf8.elementsEqual(path.utf8) else { throw invalid([previous, path]) }
        continue
      }
      if batch.count >= 128 || bytes + cost > 32 * 1024 {
        try read(batch)
        batch.removeAll(keepingCapacity: true)
        bytes = 0
      }
      batch.append(path)
      bytes += cost
    }
    if !batch.isEmpty { try read(batch) }
  }

  func entries(for paths: [String], in listing: Listing) throws -> [String: Entry] {
    let arguments: [String]
    let invalid: ([String]) -> any Error
    switch listing {
    case .tree(let sha):
      arguments = ["--literal-pathspecs", "ls-tree", "-z", sha, "--"]
      invalid = RepositorySafeSyncError.unsafeRemoteChanges
    case .index:
      arguments = ["--literal-pathspecs", "ls-files", "--stage", "-z", "--"]
      invalid = invalidLocal
    }
    var result: [String: Entry] = [:]
    try eachBatch(paths, invalid: invalid) { batch in
      var missing = Set(batch)
      let text = try output(arguments + batch)
      guard text.isEmpty || text.last == "\0" else { throw invalid(batch) }
      // Untracked files have no index entry, but every requested tree path is required.
      let records = text.split(separator: "\0", omittingEmptySubsequences: false)
      for record in records.dropLast() {
        guard let tab = record.firstIndex(of: "\t") else { throw invalid(batch) }
        let path = String(record[record.index(after: tab)...])
        let fields = record[..<tab].split(separator: " ")
        guard let expected = missing.remove(path), expected.utf8.elementsEqual(path.utf8),
          fields.count == 3
        else { throw invalid(batch) }
        let mode = String(fields[0])
        let blob: String
        switch listing {
        case .tree:
          guard fields[1] == "blob", mode == "100644" || mode == "100755" else {
            throw invalid([path])
          }
          blob = String(fields[2])
        case .index:
          guard fields[2] == "0", mode != "160000" else { throw invalid([path]) }
          blob = String(fields[1])
        }
        guard Self.isObjectID(blob) else { throw invalid([path]) }
        result[path] = Entry(mode: mode, blobOID: blob)
      }
      if case .tree = listing, !missing.isEmpty { throw invalid(missing.sorted()) }
    }
    return result
  }

  func requireNoFilters(_ paths: [String]) throws {
    let names = ["filter", "working-tree-encoding"]
    let text = try output(["check-attr", "-z"] + names + ["--"] + paths)
    let fields = text.split(separator: "\0", omittingEmptySubsequences: false)
    guard fields.count == paths.count * 6 + 1, fields.last?.isEmpty == true else {
      throw invalidLocal(paths)
    }
    var offset = 0
    for path in paths {
      for name in names {
        let value = fields[offset + 2].lowercased()
        guard fields[offset].utf8.elementsEqual(path.utf8), fields[offset + 1] == name,
          value == "unspecified" || value == "unset"
        else { throw invalidLocal([path]) }
        offset += 3
      }
    }
  }

  func worktreeBlobs(_ paths: [String]) throws -> [String: String] {
    var result: [String: String] = [:]
    try eachBatch(paths, invalid: invalidLocal) { batch in
      try requireNoFilters(batch)
      let text = try output(["hash-object", "--no-filters", "--"] + batch)
      let hashes = text.split(separator: "\n", omittingEmptySubsequences: false)
      guard hashes.count == batch.count + 1, hashes.last?.isEmpty == true else {
        throw invalidLocal(batch)
      }
      for (path, hash) in zip(batch, hashes) {
        let oid = String(hash)
        guard Self.isObjectID(oid) else { throw invalidLocal([path]) }
        result[path] = oid
      }
    }
    return result
  }
}
