import Foundation
import PublishingAICore
import PublishingDomainContracts
import PublishingKnowledgeCore

struct WorkbenchResolvedDefaults {
  let knowledgeLibraryService: KnowledgeLibraryService
  let knowledgeStartsAutomaticServices: Bool
  let managedAttachmentFileStore: ManagedAttachmentFileStore
  let rssReaderFileURL: URL?
  let workspaceBackupDirectoryURL: URL?
  let aiDataSharingConsentStore: AIDataSharingConsentStore
  let newArticleFrontMatterPreset: @MainActor () -> String
}

enum WorkbenchIsolatedDefaults {
  @MainActor
  static func resolve(
    persistence: WorkbenchPersistence,
    knowledgeLibraryService: KnowledgeLibraryService?,
    knowledgeStartsAutomaticServices: Bool?,
    managedAttachmentFileStore: ManagedAttachmentFileStore?,
    rssReaderFileURL: URL?,
    workspaceBackupDirectoryURL: URL?,
    keychainTokenStore: KeychainTokenStore,
    repositoryTokenStore: KeychainTokenStore,
    deploymentTokenStore: KeychainTokenStore,
    aiDataSharingConsentStore: AIDataSharingConsentStore?,
    newArticleFrontMatterPreset: (@MainActor () -> String)?
  ) -> WorkbenchResolvedDefaults {
    let isCustomPersistence =
      persistence.fileURL.standardizedFileURL
      != WorkbenchPersistence.defaultFileURL().standardizedFileURL
    let isEphemeralIsolation =
      isCustomPersistence
      && (keychainTokenStore.usesInMemoryBackend
        || repositoryTokenStore.usesInMemoryBackend
        || deploymentTokenStore.usesInMemoryBackend)
    let baseDirectory = persistence.fileURL.deletingLastPathComponent()

    let resolvedKnowledge =
      knowledgeLibraryService
      ?? (isCustomPersistence
        ? KnowledgeLibraryService(
          rootURL: baseDirectory.appendingPathComponent("KnowledgeLibrary", isDirectory: true),
          allowsCloudTransfers: !isEphemeralIsolation
        )
        : KnowledgeLibraryService())
    let resolvedStartsAutomaticServices =
      knowledgeStartsAutomaticServices ?? !isEphemeralIsolation
    let resolvedManagedAttachments =
      managedAttachmentFileStore
      ?? (isCustomPersistence
        ? ManagedAttachmentFileStore(
          rootDirectoryURL: baseDirectory.appendingPathComponent(
            "ManagedAttachments", isDirectory: true)
        )
        : ManagedAttachmentFileStore())
    let resolvedRSSReaderFileURL =
      rssReaderFileURL
      ?? (isCustomPersistence
        ? baseDirectory
          .appendingPathComponent("RSSReader", isDirectory: true)
          .appendingPathComponent("reader.sqlite", isDirectory: false)
        : nil)
    let resolvedWorkspaceBackupDirectoryURL =
      workspaceBackupDirectoryURL
      ?? (isCustomPersistence
        ? baseDirectory.appendingPathComponent("WorkspaceBackups", isDirectory: true)
        : nil)
    let resolvedConsentStore: AIDataSharingConsentStore
    if let aiDataSharingConsentStore {
      resolvedConsentStore = aiDataSharingConsentStore
    } else if isEphemeralIsolation {
      let id = UUID().uuidString
      let suite = UserDefaults(suiteName: "RepoPress.IsolatedConsent.\(id)") ?? .standard
      resolvedConsentStore = AIDataSharingConsentStore(
        defaults: suite,
        storageKey: "isolated.\(id).allowed",
        remoteAIEnabledStorageKey: "isolated.\(id).enabled"
      )
    } else {
      resolvedConsentStore = AIDataSharingConsentStore()
    }
    let resolvedPreset: @MainActor () -> String
    if let newArticleFrontMatterPreset {
      resolvedPreset = newArticleFrontMatterPreset
    } else if isEphemeralIsolation {
      resolvedPreset = { NewArticleFrontMatterPreset.recommended }
    } else {
      resolvedPreset = {
        UserDefaults.standard.string(forKey: NewArticleFrontMatterPreset.preferenceKey)
          ?? NewArticleFrontMatterPreset.recommended
      }
    }

    return WorkbenchResolvedDefaults(
      knowledgeLibraryService: resolvedKnowledge,
      knowledgeStartsAutomaticServices: resolvedStartsAutomaticServices,
      managedAttachmentFileStore: resolvedManagedAttachments,
      rssReaderFileURL: resolvedRSSReaderFileURL,
      workspaceBackupDirectoryURL: resolvedWorkspaceBackupDirectoryURL,
      aiDataSharingConsentStore: resolvedConsentStore,
      newArticleFrontMatterPreset: resolvedPreset
    )
  }
}
