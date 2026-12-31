/// One result per selected file, in input order. Only successful copies count
/// toward the net size change. A negative saving indicates a larger output.
package struct RepositoryImageImportReport: Equatable, Sendable {
  package enum Privacy: Equatable, Sendable {
    case noFindings
    case retained(hasGPS: Bool)
    case notFullyChecked
    case sanitized
  }

  package enum Skip: Error, Equatable, Sendable {
    case unsupported, duplicate, alreadyInFolder, cannotSanitize
  }

  package struct Copy: Equatable, Sendable {
    package let name: String
    package let privacy: Privacy
    package let savedBytes: Int64

    package init(name: String, privacy: Privacy, savedBytes: Int64) {
      self.name = name
      self.privacy = privacy
      self.savedBytes = savedBytes
    }
  }

  package enum Outcome: Equatable, Sendable {
    case imported(Copy)
    case skipped(Skip)
    case failed(String)
  }

  package struct Item: Equatable, Sendable {
    package let filename: String
    package let outcome: Outcome

    package init(filename: String, outcome: Outcome) {
      self.filename = filename
      self.outcome = outcome
    }
  }

  package let items: [Item]
  package private(set) var imported = 0
  package private(set) var skipped = 0
  package private(set) var failed = 0
  package private(set) var savedBytes: Int64 = 0
  package private(set) var needsReview = 0

  package init(items: [Item]) {
    self.items = items
    for item in items {
      switch item.outcome {
      case .imported(let copy):
        imported += 1
        savedBytes += copy.savedBytes
        switch copy.privacy {
        case .retained, .notFullyChecked: needsReview += 1
        case .noFindings, .sanitized: break
        }
      case .skipped: skipped += 1
      case .failed: failed += 1
      }
    }
  }
}
