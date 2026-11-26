import Foundation
import PublishingAICore

/// Transient feedback belongs to the explicit operation and connection that produced it.
/// Never seed this state from the workbench-wide action message when opening a page.
struct AIConnectionScopedFeedback: Equatable {
  let identity: String
  let message: String?

  func message(for identity: String) -> String? {
    self.identity == identity ? message : nil
  }
}

/// Created only by a completed, explicit configuration action, never by mounting the page.
struct AIAutomaticModelDiscoveryIntent: Equatable {
  let id = UUID()
  let identity: String

  init(connectionID: UUID, config: AIProviderConfig) {
    identity = connectionID.uuidString + "|" + config.dataSharingConsentIdentifier
  }
}

struct AIAutomaticModelDiscoveryState {
  private(set) var consumedIntentID: UUID?

  mutating func consume(
    _ intent: AIAutomaticModelDiscoveryIntent?, identity: String, isReady: Bool
  ) -> Bool {
    guard isReady, let intent, intent.identity == identity,
      consumedIntentID != intent.id
    else { return false }
    consumedIntentID = intent.id
    return true
  }
}

struct AIModelDiscoveryAccessState: Equatable {
  let hasCredential: Bool
  let hasCredentialFailure: Bool
  let isAuthorized: Bool
  let storageMode: String
}

struct AIAutomaticModelDiscoverySchedule: Equatable {
  let intent: AIAutomaticModelDiscoveryIntent?
  let identity: String
  let isReady: Bool
  let accessState: AIModelDiscoveryAccessState?
  let baseURL: String
  let model: String
  let requiresAPIKey: Bool
}

struct AIConnectionDraftSwitch: Equatable {
  let sourceIdentity: String
  let targetID: UUID

  func matches(sourceIdentity: String, availableIDs: [UUID]) -> Bool {
    self.sourceIdentity == sourceIdentity && availableIDs.contains(targetID)
  }
}
