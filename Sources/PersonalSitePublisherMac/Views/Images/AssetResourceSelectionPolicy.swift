import Foundation

/// Preserves an explicit resource selection across scans. The first completed
/// scan can select safe-to-prepare candidates; every later scan only removes
/// paths that no longer exist. Cleanup candidates default to no selection
/// because even a complete static scan cannot rule out dynamic references.
enum AssetResourceSelectionPolicy {
  static func normalizedSelection(
    currentSelection: Set<String>,
    candidates: Set<String>,
    hasInitializedSelection: Bool,
    selectsInitially: Bool = true
  ) -> (selection: Set<String>, hasInitializedSelection: Bool) {
    guard hasInitializedSelection else {
      return (selectsInitially ? candidates : [], true)
    }
    return (currentSelection.intersection(candidates), true)
  }
}

enum AssetResourceIdentifier {
  static func token(for path: String) -> String {
    path.unicodeScalars
      .map { scalar in
        scalar.isASCII
          && (scalar == "-" || scalar == "_" || scalar == "." || scalar == "/"
            || scalar.properties.isASCIIHexDigit || scalar.properties.isAlphabetic)
          ? String(scalar) : "-"
      }
      .joined()
      .replacingOccurrences(of: "/", with: "-")
  }
}
