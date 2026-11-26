import Foundation

extension WorkbenchStore {
  public func updateActiveProfile(_ profile: SiteProfile) {
    let previousProfile = publishingStore.profiles.first(where: { $0.id == profile.id })
    let synchronizedProfile = synchronizeSelectedAIConnectionIfNeeded(with: profile)
    if let previousProfile,
      previousProfile.aiConnectionProfileID != synchronizedProfile.aiConnectionProfileID
    {
      aiStore.cancelNonStreamingAuthorization(profileID: profile.id)
      aiStore.invalidateLegacyModelBudget(
        connectionID: previousProfile.aiConnectionProfileID, siteID: profile.id
      )
    }
    publishingStore.activeProfile = synchronizedProfile
    if previousProfile.map(DraftRepositoryIdentity.init(profile:))
      != DraftRepositoryIdentity(profile: synchronizedProfile)
    {
      publishingStore.drafts = publishingStore.drafts.map { draft in
        guard draft.belongs(toSiteProfileID: synchronizedProfile.id) else { return draft }
        var normalized = draft
        normalized.normalizeRepositoryBinding(for: synchronizedProfile)
        return normalized
      }
    }
    invalidateDraftDerivedCaches()
  }

  /// Applies an active-profile edit and reports success only after that exact
  /// profile and any repository-binding normalization have reached the primary
  /// persistence snapshot. A failed primary write restores every in-memory
  /// value touched by `updateActiveProfile`, so a later autosave cannot commit
  /// a half-finished confirmation flow.
  @discardableResult
  public func commitActiveProfileSynchronously(_ profile: SiteProfile) -> Bool {
    let previousProfiles = publishingStore.profiles
    let previousDrafts = publishingStore.drafts
    let previousAIConnectionProfiles = aiConnectionProfiles

    updateActiveProfile(profile)
    _ = saveCurrentStateSynchronously()
    guard
      !persistenceStore.isRecoveryWriteProtected,
      !persistenceStore.hasUnsavedChanges
    else {
      publishingStore.profiles = previousProfiles
      publishingStore.drafts = previousDrafts
      aiConnectionProfiles = previousAIConnectionProfiles
      invalidateDraftDerivedCaches()
      return false
    }
    return true
  }

  /// Keeps callers that still edit the legacy site-owned AI config compatible
  /// with reusable connection profiles. A shared connection remains the source
  /// of truth, so an inline edit updates every site currently selecting it.
  private func synchronizeSelectedAIConnectionIfNeeded(with profile: SiteProfile) -> SiteProfile {
    guard
      let existingProfile = publishingStore.profiles.first(where: { $0.id == profile.id }),
      existingProfile.aiConnectionProfileID == profile.aiConnectionProfileID,
      existingProfile.aiProviderConfig != profile.aiProviderConfig,
      let connectionID = profile.aiConnectionProfileID,
      let connectionIndex = aiConnectionProfiles.firstIndex(where: { $0.id == connectionID })
    else {
      return profile
    }

    guard
      invalidateAIConnectionProfileCredentialsIfNeeded(
        from: aiConnectionProfiles[connectionIndex].config,
        to: profile.aiProviderConfig,
        connectionProfileID: connectionID
      )
    else {
      var rejectedProfile = profile
      rejectedProfile.aiProviderConfig = existingProfile.aiProviderConfig
      return rejectedProfile
    }
    aiStore.cancelNonStreamingAuthorization(connectionID: connectionID)
    aiConnectionProfiles[connectionIndex].config = profile.aiProviderConfig
    for siteIndex in publishingStore.profiles.indices
    where publishingStore.profiles[siteIndex].aiConnectionProfileID == connectionID {
      publishingStore.profiles[siteIndex].aiProviderConfig = profile.aiProviderConfig
    }
    return profile
  }

  func setProfiles(_ profiles: [SiteProfile]) {
    publishingStore.profiles = profiles
    invalidateDraftDerivedCaches()
  }

  func setDrafts(_ drafts: [ArticleDraft]) {
    publishingStore.drafts = drafts.map { draft in
      var normalized = draft
      if normalized.isGeneralDraft {
        normalized.detachFromRepository()
      } else {
        normalized.normalizeRepositoryBinding(for: profile(for: normalized))
      }
      return normalized
    }
    invalidateDraftDerivedCaches()
  }

  func setRepositoryReport(_ report: RepositoryScanReport?) {
    repositoryStore.replaceRepositoryReport(report, profileID: activeProfileID)
    invalidateDraftDerivedCaches()
  }

  func setImageWorkbenchReport(_ report: ImageWorkbenchReport?) {
    publishingStore.imageWorkbenchReport = report
    // Per-draft reports drive the selected image inspector directly. Draft
    // queue image counts come from the site-wide summary, whose refresh path
    // owns the corresponding cache invalidation.
  }

  func setSelectedDraftID(_ draftID: UUID?) {
    publishingStore.selectedDraftID = draftID
  }

  func setSelectedSection(_ section: WorkspaceSection) {
    publishingStore.selectedSection = section
  }

  func setPreflightIssues(_ issues: [PreflightIssue]) {
    publishingStore.preflightIssues = issues
    guard let draftID = selectedDraftID,
      let key = draftScopedPreflightRequestKey(for: draftID), !key.hasPendingBody
    else { return }
    let generation = beginDraftPreflightCalculation(for: draftID)
    let result = DraftPreflightResult(
      context: DraftExecutionContext(
        draftID: draftID, profileID: key.profile.id, bodyRevision: key.bodyRevision
      ),
      issues: issues
    )
    _ = installDraftPreflightSnapshot(
      makeDraftPreflightSnapshot(result: result, requestKey: key), generation: generation
    )
  }

}
