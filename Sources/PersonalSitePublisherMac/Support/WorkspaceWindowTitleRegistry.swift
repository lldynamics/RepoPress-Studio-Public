import Foundation
import Observation

@MainActor
@Observable
final class WorkspaceWindowTitle {
  let registrationID = UUID()
  fileprivate(set) var display = ""
}

/// Gives same-content workspace windows a small ordinal while keeping their
/// persistent scene identity out of the user-facing title.
@MainActor
final class WorkspaceWindowTitleRegistry {
  static let shared = WorkspaceWindowTitleRegistry()

  private struct Registration {
    let windowID: UUID
    let baseTitle: String
    let sequence: UInt64
    let title: WorkspaceWindowTitle?
  }

  private var registrations: [UUID: Registration] = [:]
  private var nextSequence: UInt64 = 0

  func register(
    windowID: UUID, registrationID: UUID, baseTitle: String, title: WorkspaceWindowTitle? = nil
  ) {
    let oldTitle = registrations[registrationID]?.baseTitle
    if let registration = registrations[registrationID] {
      guard
        registration.windowID != windowID || registration.baseTitle != baseTitle
          || registration.title !== title
      else { return }
      registrations[registrationID] = Registration(
        windowID: windowID,
        baseTitle: baseTitle,
        sequence: registration.sequence, title: title
      )
    } else {
      nextSequence &+= 1
      registrations[registrationID] = Registration(
        windowID: windowID,
        baseTitle: baseTitle,
        sequence: nextSequence, title: title
      )
    }
    if let oldTitle, oldTitle != baseTitle { refresh(oldTitle) }
    refresh(baseTitle)
  }

  func unregister(_ registrationID: UUID) {
    if let old = registrations.removeValue(forKey: registrationID) { refresh(old.baseTitle) }
  }

  private func refresh(_ baseTitle: String) {
    for (index, item) in matching(baseTitle).enumerated() {
      guard let title = item.value.title else { continue }
      let next = index == 0 ? baseTitle : "\(baseTitle) \(index + 1)"
      if title.display != next { title.display = next }
    }
  }

  private func matching(_ baseTitle: String) -> [(key: UUID, value: Registration)] {
    registrations
      .filter { $0.value.baseTitle == baseTitle }
      .sorted { lhs, rhs in
        if lhs.value.sequence != rhs.value.sequence {
          return lhs.value.sequence < rhs.value.sequence
        }
        return lhs.key.uuidString < rhs.key.uuidString
      }

  }

  func displayTitle(for registrationID: UUID, baseTitle: String) -> String {
    let matchingRegistrations = matching(baseTitle)
    guard matchingRegistrations.count > 1,
      let index = matchingRegistrations.firstIndex(where: { $0.key == registrationID })
    else { return baseTitle }

    return index == 0 ? baseTitle : "\(baseTitle) \(index + 1)"
  }
}
