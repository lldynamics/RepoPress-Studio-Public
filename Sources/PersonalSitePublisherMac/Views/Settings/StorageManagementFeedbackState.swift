import Foundation
import SwiftUI

enum StorageManagementFeedbackScope: Hashable {
  case knowledge
  case rss
  case backup
  case relocation
}

struct StorageManagementScopedMessage: Equatable {
  var message: String?
  var error: String?
}

struct StorageManagementFeedbackState: Equatable {
  private var entries: [StorageManagementFeedbackScope: StorageManagementScopedMessage] = [:]

  subscript(scope: StorageManagementFeedbackScope) -> StorageManagementScopedMessage {
    entries[scope] ?? StorageManagementScopedMessage()
  }

  mutating func clear(_ scope: StorageManagementFeedbackScope) {
    entries[scope] = nil
  }

  mutating func setSuccess(_ message: String, for scope: StorageManagementFeedbackScope) {
    entries[scope] = StorageManagementScopedMessage(message: message, error: nil)
  }

  mutating func setError(_ error: String?, for scope: StorageManagementFeedbackScope) {
    entries[scope] = StorageManagementScopedMessage(message: nil, error: error)
  }
}

struct StorageScopedFeedbackBanner: View {
  let feedback: StorageManagementScopedMessage

  var body: some View {
    if let message = feedback.message {
      AccessibleStatusMessage(
        message: message,
        severity: .success,
        announcesNonUrgentStatus: true
      )
      .textSelection(.enabled)
    }
    if let error = feedback.error {
      AccessibleStatusMessage(message: error, severity: .error)
        .textSelection(.enabled)
    }
  }
}
