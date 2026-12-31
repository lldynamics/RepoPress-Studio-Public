import Foundation

/// Keep a batch on the main actor from the first revision check through compensation.
@MainActor
enum MarkdownBatchBodyTransaction {
  struct Change {
    let id: UUID
    let title: String
    let before: String
    let after: String
  }

  enum Status: Equatable {
    case pending, applied, restored, conflict, needsReview
  }

  struct Outcome {
    let changes: [Change]
    let states: [Status]
    var recoveryFailure: String?

    var completed: Bool { recoveryFailure == nil && states.allSatisfy { $0 == .applied } }

    var report: String {
      if let recoveryFailure { return recoveryFailure }
      return zip(changes, states).map { change, status in
        let label: String
        switch status {
        case .pending: label = String(localized: "未执行")
        case .applied: label = String(localized: "已写入")
        case .restored: label = String(localized: "已恢复")
        case .conflict: label = String(localized: "版本冲突，保留现有内容")
        case .needsReview: label = String(localized: "写入后发生变化，请核对版本历史")
        }
        return "\(change.title) [\(change.id.uuidString.prefix(8))] · \(label)"
      }.joined(separator: "\n")
    }
  }

  static func perform(
    _ changes: [Change], revisionMatching: (UUID, String) -> UInt64?,
    prepareRecovery: (Set<UUID>) -> String? = { _ in nil },
    write: (UUID, String, UInt64) -> UInt64?
  ) -> Outcome {
    let baseline = changes.map { revisionMatching($0.id, $0.before) }
    var states = [Status](repeating: .pending, count: changes.count)
    var accepted = [UInt64]()
    var ids = Set<UUID>()
    for (index, change) in changes.enumerated() {
      guard ids.insert(change.id).inserted, baseline[index] != nil else {
        states[index] = .conflict
        continue
      }
    }
    if states.contains(.conflict) { return Outcome(changes: changes, states: states) }
    if !ids.isEmpty, let failure = prepareRecovery(ids) {
      return Outcome(changes: changes, states: states, recoveryFailure: failure)
    }
    for (index, change) in changes.enumerated() {
      guard let revision = baseline[index],
        let updated = write(change.id, change.after, revision)
      else {
        states[index] = .conflict
        for prior in accepted.indices.reversed() {
          let item = changes[prior]
          if revisionMatching(item.id, item.after) == accepted[prior],
            write(item.id, item.before, accepted[prior]) != nil
          {
            states[prior] = .restored
          } else {
            states[prior] = .needsReview
          }
        }
        break
      }
      accepted.append(updated)
      states[index] = .applied
    }
    return Outcome(changes: changes, states: states)
  }
}
