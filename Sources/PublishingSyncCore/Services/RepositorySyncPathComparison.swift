import Darwin
import Foundation

/// Match Git's relative file names using the destination volume's case semantics.
struct RepositorySyncPathComparison {
  let caseSensitive: Bool

  init(root: URL) throws {
    caseSensitive =
      try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
      .volumeSupportsCaseSensitiveNames == true
  }

  func key(_ path: String) -> String {
    let name = path.hasSuffix("/") ? String(path.dropLast()) : path
    return caseSensitive
      ? name : name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
  }

  /// Match exact paths, ancestors and descendants while retaining every
  /// alias and its position in Git's original list.
  struct Index {
    private let comparison: RepositorySyncPathComparison
    private var files: [String: [Int]] = [:]
    private var children: [String: [Int]] = [:]

    init(paths: [String], root: URL) throws {
      comparison = try RepositorySyncPathComparison(root: root)
      files.reserveCapacity(paths.count)
      for (index, path) in paths.enumerated() {
        let key = comparison.key(path)
        files[key, default: []].append(index)
        for separator in key.indices where key[separator] == "/" {
          children[String(key[..<separator]), default: []].append(index)
        }
      }
    }

    func overlappingIndices(for path: String) -> [Int] {
      let key = comparison.key(path)
      var matches = files[key] ?? []
      if let nested = children[key] { matches += nested }
      for separator in key.indices where key[separator] == "/" {
        if let parent = files[String(key[..<separator])] { matches += parent }
      }
      if matches.count > 1 { matches.sort() }
      return matches
    }
  }

  static func isAbsent(_ url: URL) throws -> Bool {
    var info = stat()
    if lstat(url.path, &info) == 0 { return false }
    if errno == ENOENT { return true }
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
}
