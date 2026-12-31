import Foundation
import PublishingDomainContracts

struct WorkbenchPersistenceSnapshotInput: Sendable {
  let profiles: [SiteProfile]
  let aiConnectionProfiles: [AIConnectionProfile]
  let activeProfileID: UUID
  var drafts: [ArticleDraft]
  let softwareGuideSeedVersion: Int
  let writingPreferencesByProfileID: [UUID: SiteWritingPreferences]
  let customMarkdownSnippets: [MarkdownSnippet]
  let markdownEditorSessionStates: [UUID: MarkdownEditorSessionState]
  var draftVersions: [DraftVersionSnapshot]
  let recycledDrafts: [RecycledDraft]
  let draftRepositoryCleanupRequests: [DraftRepositoryCleanupRequest]
  let releaseRecords: [ReleaseRecord]
  let publishExecutionRecords: [PublishExecutionRecord]
  let maintenanceOperationRecords: [MaintenanceOperationRecord]
  var aiMetadataApplicationRecords: [AIPublishingMetadataApplicationRecord]
  let automationRunRecords: [WorkbenchAutomationRunRecord]
  let aiChatCustomPrompts: [AIPublishingCustomPrompt]
  let aiConversations: [AIConversation]
  let activeAIConversationIDsByDraftID: [UUID: UUID]
  let activeAIConversationIDsByScope: [String: UUID]
  var seoSocialPreviewSnapshots: [UUID: SEOSocialPreviewSnapshot]
  let privacySettings: PrivacyProtectionSettings
  let repositoryAutoSyncSettings: RepositoryAutoSyncSettings
  let repositoryAutoSyncState: RepositoryAutoSyncState
  let repositoryAutoSyncSettingsByProfileID: [UUID: RepositoryAutoSyncSettings]
  let repositoryAutoSyncStateByProfileID: [UUID: RepositoryAutoSyncState]
  let remoteRepositoryAccessCheck: RemoteRepositoryAccessCheck?
  let remoteRepositoryAccessCheckByProfileID: [UUID: RemoteRepositoryAccessCheck]
  let deploymentPollingSettings: DeploymentPollingSettings
  let deploymentPollingState: DeploymentPollingState
  let deploymentPollingSettingsByProfileID: [UUID: DeploymentPollingSettings]
  let deploymentPollingStateByProfileID: [UUID: DeploymentPollingState]
  let deploymentStatusSnapshots: [UUID: DeploymentStatusSnapshot]
  let deploymentStatusHistory: [UUID: [DeploymentStatusSnapshot]]
  let deferredProjectFileWrites: [SiteDraftFileSaveFailure]

  init(
    profiles: [SiteProfile],
    aiConnectionProfiles: [AIConnectionProfile],
    activeProfileID: UUID,
    drafts: [ArticleDraft],
    softwareGuideSeedVersion: Int,
    writingPreferencesByProfileID: [UUID: SiteWritingPreferences] = [:],
    customMarkdownSnippets: [MarkdownSnippet],
    markdownEditorSessionStates: [UUID: MarkdownEditorSessionState],
    draftVersions: [DraftVersionSnapshot],
    recycledDrafts: [RecycledDraft],
    draftRepositoryCleanupRequests: [DraftRepositoryCleanupRequest],
    releaseRecords: [ReleaseRecord],
    publishExecutionRecords: [PublishExecutionRecord] = [],
    maintenanceOperationRecords: [MaintenanceOperationRecord],
    aiMetadataApplicationRecords: [AIPublishingMetadataApplicationRecord],
    automationRunRecords: [WorkbenchAutomationRunRecord],
    aiChatCustomPrompts: [AIPublishingCustomPrompt],
    aiConversations: [AIConversation],
    activeAIConversationIDsByDraftID: [UUID: UUID],
    activeAIConversationIDsByScope: [String: UUID],
    seoSocialPreviewSnapshots: [UUID: SEOSocialPreviewSnapshot],
    privacySettings: PrivacyProtectionSettings,
    repositoryAutoSyncSettings: RepositoryAutoSyncSettings,
    repositoryAutoSyncState: RepositoryAutoSyncState,
    repositoryAutoSyncSettingsByProfileID: [UUID: RepositoryAutoSyncSettings],
    repositoryAutoSyncStateByProfileID: [UUID: RepositoryAutoSyncState],
    remoteRepositoryAccessCheck: RemoteRepositoryAccessCheck?,
    remoteRepositoryAccessCheckByProfileID: [UUID: RemoteRepositoryAccessCheck],
    deploymentPollingSettings: DeploymentPollingSettings,
    deploymentPollingState: DeploymentPollingState,
    deploymentPollingSettingsByProfileID: [UUID: DeploymentPollingSettings],
    deploymentPollingStateByProfileID: [UUID: DeploymentPollingState],
    deploymentStatusSnapshots: [UUID: DeploymentStatusSnapshot],
    deploymentStatusHistory: [UUID: [DeploymentStatusSnapshot]],
    deferredProjectFileWrites: [SiteDraftFileSaveFailure] = []
  ) {
    self.profiles = profiles
    self.aiConnectionProfiles = aiConnectionProfiles
    self.activeProfileID = activeProfileID
    self.drafts = drafts
    self.softwareGuideSeedVersion = softwareGuideSeedVersion
    self.writingPreferencesByProfileID = writingPreferencesByProfileID
    self.customMarkdownSnippets = customMarkdownSnippets
    self.markdownEditorSessionStates = markdownEditorSessionStates
    self.draftVersions = draftVersions
    self.recycledDrafts = recycledDrafts
    self.draftRepositoryCleanupRequests = draftRepositoryCleanupRequests
    self.releaseRecords = releaseRecords
    self.publishExecutionRecords = publishExecutionRecords
    self.maintenanceOperationRecords = maintenanceOperationRecords
    self.aiMetadataApplicationRecords = aiMetadataApplicationRecords
    self.automationRunRecords = automationRunRecords
    self.aiChatCustomPrompts = aiChatCustomPrompts
    self.aiConversations = aiConversations
    self.activeAIConversationIDsByDraftID = activeAIConversationIDsByDraftID
    self.activeAIConversationIDsByScope = activeAIConversationIDsByScope
    self.seoSocialPreviewSnapshots = seoSocialPreviewSnapshots
    self.privacySettings = privacySettings
    self.repositoryAutoSyncSettings = repositoryAutoSyncSettings
    self.repositoryAutoSyncState = repositoryAutoSyncState
    self.repositoryAutoSyncSettingsByProfileID = repositoryAutoSyncSettingsByProfileID
    self.repositoryAutoSyncStateByProfileID = repositoryAutoSyncStateByProfileID
    self.remoteRepositoryAccessCheck = remoteRepositoryAccessCheck
    self.remoteRepositoryAccessCheckByProfileID = remoteRepositoryAccessCheckByProfileID
    self.deploymentPollingSettings = deploymentPollingSettings
    self.deploymentPollingState = deploymentPollingState
    self.deploymentPollingSettingsByProfileID = deploymentPollingSettingsByProfileID
    self.deploymentPollingStateByProfileID = deploymentPollingStateByProfileID
    self.deploymentStatusSnapshots = deploymentStatusSnapshots
    self.deploymentStatusHistory = deploymentStatusHistory
    self.deferredProjectFileWrites = deferredProjectFileWrites
  }
}

extension WorkbenchPersistence {
  /// Performs all existing snapshot normalization away from MainActor.
  func snapshot(from input: WorkbenchPersistenceSnapshotInput) -> WorkbenchSnapshot {
    WorkbenchSnapshot(
      profiles: input.profiles,
      aiConnectionProfiles: input.aiConnectionProfiles,
      activeProfileID: input.activeProfileID,
      drafts: input.drafts,
      softwareGuideSeedVersion: input.softwareGuideSeedVersion,
      writingPreferencesByProfileID: input.writingPreferencesByProfileID,
      customMarkdownSnippets: input.customMarkdownSnippets,
      markdownEditorSessionStates: input.markdownEditorSessionStates,
      draftVersions: input.draftVersions,
      recycledDrafts: input.recycledDrafts,
      draftRepositoryCleanupRequests: input.draftRepositoryCleanupRequests,
      releaseRecords: input.releaseRecords,
      publishExecutionRecords: input.publishExecutionRecords,
      maintenanceOperationRecords: input.maintenanceOperationRecords,
      aiMetadataApplicationRecords: input.aiMetadataApplicationRecords,
      automationRunRecords: input.automationRunRecords,
      aiChatCustomPrompts: input.aiChatCustomPrompts,
      aiConversations: input.aiConversations,
      activeAIConversationIDsByDraftID: input.activeAIConversationIDsByDraftID,
      activeAIConversationIDsByScope: input.activeAIConversationIDsByScope,
      seoSocialPreviewSnapshots: Array(input.seoSocialPreviewSnapshots.values),
      privacySettings: input.privacySettings,
      privacyProtectionEvents: [],
      repositoryAutoSyncSettings: input.repositoryAutoSyncSettings,
      repositoryAutoSyncState: input.repositoryAutoSyncState,
      repositoryAutoSyncSettingsByProfileID: input.repositoryAutoSyncSettingsByProfileID,
      repositoryAutoSyncStateByProfileID: input.repositoryAutoSyncStateByProfileID,
      remoteRepositoryAccessCheck: input.remoteRepositoryAccessCheck,
      remoteRepositoryAccessCheckByProfileID: input.remoteRepositoryAccessCheckByProfileID,
      deploymentPollingSettings: input.deploymentPollingSettings,
      deploymentPollingState: input.deploymentPollingState,
      deploymentPollingSettingsByProfileID: input.deploymentPollingSettingsByProfileID,
      deploymentPollingStateByProfileID: input.deploymentPollingStateByProfileID,
      deploymentStatusSnapshots: Array(input.deploymentStatusSnapshots.values),
      deploymentStatusHistory: input.deploymentStatusHistory,
      deferredProjectFileWrites: input.deferredProjectFileWrites
    )
  }
}

@MainActor
extension WorkbenchPersistence {
  /// Freezes store state on MainActor without constructing a normalized snapshot.
  func snapshotInput(from store: WorkbenchStore) -> WorkbenchPersistenceSnapshotInput {
    WorkbenchPersistenceSnapshotInput(
      profiles: store.profiles,
      aiConnectionProfiles: store.aiConnectionProfiles,
      activeProfileID: store.activeProfileID,
      drafts: draftsForCheckpoint(in: store),
      softwareGuideSeedVersion: store.softwareGuideSeedVersion,
      writingPreferencesByProfileID: store.writingPreferences.values,
      customMarkdownSnippets: store.customMarkdownSnippets,
      markdownEditorSessionStates: store.markdownEditorSessionStates,
      draftVersions: store.draftVersions,
      recycledDrafts: store.recycledDrafts,
      draftRepositoryCleanupRequests: store.draftRepositoryCleanupRequests,
      releaseRecords: store.releaseRecords,
      publishExecutionRecords: store.publishingStore.publishSession.executionRecords,
      maintenanceOperationRecords: store.maintenanceOperationRecords,
      aiMetadataApplicationRecords: store.aiMetadataApplicationRecords,
      automationRunRecords: store.automationRunRecords,
      aiChatCustomPrompts: store.aiChatCustomPrompts,
      aiConversations: store.aiConversations,
      activeAIConversationIDsByDraftID: store.activeAIConversationIDsByDraftID,
      activeAIConversationIDsByScope: store.activeAIConversationIDsByScope,
      seoSocialPreviewSnapshots: store.seoSocialPreviewSnapshots,
      privacySettings: store.privacySettings,
      repositoryAutoSyncSettings: store.repositoryAutoSyncSettings,
      repositoryAutoSyncState: store.repositoryAutoSyncState,
      repositoryAutoSyncSettingsByProfileID: store.repositoryStore
        .repositoryAutoSyncSettingsByProfileID,
      repositoryAutoSyncStateByProfileID: store.repositoryStore.repositoryAutoSyncStateByProfileID,
      remoteRepositoryAccessCheck: store.remoteRepositoryAccessCheck,
      remoteRepositoryAccessCheckByProfileID:
        store.repositoryStore.remoteRepositoryAccessCheckByProfileID,
      deploymentPollingSettings: store.deploymentPollingSettings,
      deploymentPollingState: store.deploymentPollingState,
      deploymentPollingSettingsByProfileID: store.deploymentStore
        .deploymentPollingSettingsByProfileID,
      deploymentPollingStateByProfileID: store.deploymentStore.deploymentPollingStateByProfileID,
      deploymentStatusSnapshots: store.deploymentStatusSnapshots,
      deploymentStatusHistory: store.deploymentStatusHistory,
      deferredProjectFileWrites: store.currentSiteDraftFileSaveFailures.sorted {
        $0.draftID.uuidString < $1.draftID.uuidString
      }
    )
  }

  /// Keep both sides of a conflict through checkpoints taken before the editor
  /// commits its buffer. Ordinary checkpoints can reuse the store's draft array.
  private func draftsForCheckpoint(in store: WorkbenchStore) -> [ArticleDraft] {
    let buffers = store.publishingStore.draftBodyEditorBuffers
    let drafts = store.drafts
    guard buffers.values.contains(where: \.isDirty) else { return drafts }
    let sources = Set(drafts.compactMap(\.rejectedBodyRecoverySourceDraftID))
    guard !sources.isEmpty else { return drafts }

    var result = drafts
    for (index, draft) in drafts.enumerated() {
      guard sources.contains(draft.id) || draft.rejectedBodyRecoverySourceDraftID != nil,
        let buffer = buffers[draft.id], buffer.isDirty
      else { continue }
      result[index].bodyMarkdown = buffer.bodyMarkdown
    }
    return result
  }

  /// Compatibility for synchronous library callers that already hold a store.
  /// Autosave and exit-flush paths use `snapshotInput(from:)` instead.
  func snapshot(from store: WorkbenchStore) -> WorkbenchSnapshot {
    snapshot(from: snapshotInput(from: store))
  }

  public func save(store: WorkbenchStore) {
    do {
      switch try save(snapshot(from: store)) {
      case .saved:
        store.recordPersistenceSaveSucceeded()
      case .savedWithoutBackup(let message):
        store.recordPersistenceSaveSucceeded(backupWarning: message)
      }
    } catch {
      store.recordPersistenceSaveFailed(error)
    }
  }
}

extension JSONEncoder {
  static var workbench: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return encoder
  }
}

extension JSONDecoder {
  static var workbench: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}
