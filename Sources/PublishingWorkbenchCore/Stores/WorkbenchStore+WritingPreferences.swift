import Foundation

/// The browser edits a calendar day. Keep a Mac reminder's precise time and
/// repeat interval when only the series changes, and vice versa.
struct ArticleWritingPlan: Codable, Equatable {
  let series: String
  let date: String

  init(_ draft: ArticleDraft) {
    series = draft.seriesName ?? ""
    date = draft.reviewDueAt.map { Self.day($0) } ?? ""
  }

  private static var calendar: Calendar { Calendar(identifier: .gregorian) }

  private static func day(_ date: Date) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  func applying(to draft: ArticleDraft) -> ArticleDraft? {
    let prior = ArticleWritingPlan(draft)
    var next = draft
    if series != prior.series {
      guard series.utf16.count <= 60,
        series == series.trimmingCharacters(in: .whitespacesAndNewlines)
      else { return nil }
      next.seriesName = series.isEmpty ? nil : series
      next.seriesPosition = nil
    }
    if date != prior.date {
      if date.isEmpty {
        next.reviewDueAt = nil
        next.reviewIntervalDays = nil
      } else {
        let parts = date.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let year = Int(parts[0]), (1...9999).contains(year),
          let month = Int(parts[1]), (1...12).contains(month),
          let day = Int(parts[2]), (1...31).contains(day)
        else { return nil }
        let time = draft.reviewDueAt.map {
          Self.calendar.dateComponents([.hour, .minute], from: $0)
        }
        guard
          let due = Self.calendar.date(
            from: DateComponents(
              year: year, month: month, day: day, hour: time?.hour ?? 9, minute: time?.minute ?? 0)),
          Self.day(due) == date
        else { return nil }
        next.reviewDueAt = due
      }
    }
    if self != prior { next.markEditorMetadataUpdated() }
    return next
  }
}

extension ArticleDraft {
  func isRestrictedWritingContent(in profile: SiteProfile) -> Bool {
    self.isPrivate || self.workspaceExchangeMetadata?.editingActivity?.privateHistory == true
      || [
        self.repositoryPath, self.repositoryBinding?.repositoryPath,
        self.reusedFromSourceSnapshot?.repositoryPath,
      ]
      .compactMap { $0 }.contains { profile.isPrivateContentPath($0.lowercased()) }
  }
}

extension WorkbenchStore {
  /// An article selected through a cross-site search can belong to a different
  /// profile from the one currently shown by the palette.
  package func allowsLocalSearchHistory(for draftID: UUID) -> Bool {
    guard let draft = draft(for: draftID) else { return false }
    let site = profile(for: draft)
    guard !draft.isRestrictedWritingContent(in: site),
      !site.isPrivateContentPath(site.markdownPath(for: draft).lowercased()),
      !privateContentDisplay(for: draft).isMasked
    else { return false }
    return !draftVersions.contains { version in
      version.draftID == draftID && version.draft.isRestrictedWritingContent(in: site)
    }
  }

  public func writingHomeDrafts(today: Date = Date()) -> [(draft: ArticleDraft, review: Bool)] {
    let profile = activeProfile
    let hidden = Set(
      draftVersions.compactMap { version in
        version.draft.isRestrictedWritingContent(in: profile) ? version.draftID : nil
      })
    let visible = writingDrafts.filter { draft in
      draft.softwareGuideID == nil && !hidden.contains(draft.id)
        && !draft.isRestrictedWritingContent(in: profile)
        && !profile.isPrivateContentPath(profile.markdownPath(for: draft).lowercased())
        && !privateContentDisplay(for: draft).isMasked
    }
    let identity = DraftRepositoryIdentity(profile: profile)
    let imageIssues = Set(
      (cachedImageWorkbenchSiteSummary?.draftSummaries ?? []).compactMap {
        $0.issueCount > 0 ? $0.draftID : nil
      })
    let calendar = Calendar.current
    return visible.map { draft in
      let due =
        draft.reviewDueAt.map {
          calendar.compare($0, to: today, toGranularity: .day) != .orderedDescending
        } ?? false
      // Synced/local-changed differ by a rendered document digest, but
      // neither is a sync failure. Only compare the stored binding here.
      let binding = draft.repositoryBinding
      let changedRepository = binding?.identity.map { $0 != identity } ?? false
      let review =
        due || hasAdditionalDraftRisk(draft.id)
        || DraftReviewFilter.attention.matches(
          draft, taskState: draftTaskQueue.cachedState(for: draft, profileID: profile.id),
          repositoryState: binding?.syncState,
          hasAdditionalRisk: changedRepository || imageIssues.contains(draft.id))
      return (draft, review)
    }
  }

  /// A sheet must commit against the site and revision it displayed. A stale
  /// sheet must never move a preset into a different site after a switch.
  @discardableResult
  public func saveWritingPreferences(_ value: SiteWritingPreferences, for siteID: UUID) -> Bool {
    commitWritingPreferences(value, for: siteID, plans: [:])
  }

  func commitWritingPreferences(
    _ value: SiteWritingPreferences, for siteID: UUID, plans: [UUID: ArticleWritingPlan]
  ) -> Bool {
    guard acceptsDraftEditorWrites, siteID == activeProfileID,
      value.revision == writingPreferences[siteID].revision, value.isValid
    else { return false }
    let previous = writingPreferences.values[siteID]
    let originalDrafts = drafts
    if !plans.isEmpty {
      var updated = originalDrafts
      var remaining = plans
      for index in updated.indices {
        let draft = updated[index]
        guard let plan = remaining.removeValue(forKey: draft.id) else { continue }
        guard draft.isGeneralDraft || draft.belongs(toSiteProfileID: siteID),
          let edited = plan.applying(to: draft)
        else { return false }
        updated[index] = edited
      }
      guard remaining.isEmpty else { return false }
      // Plans are workspace metadata. Do not flush a live editor buffer or
      // schedule an article write to the user's Git checkout.
      publishingStore.drafts = updated
      draftList.invalidatePresentationAndTaskQueueState()
    }
    var saved = value
    saved.revision = UUID().uuidString
    writingPreferences.replace(saved, for: siteID)
    // A general workspace save also flushes all editor buffers and pending
    // repository writes. Checkpoint the workspace alone, just like a scoped
    // save, so a bookmark cannot write an unrelated article to disk.
    persistenceStore.markUnsavedChanges()
    let input = persistenceStore.persistence.snapshotInput(from: self)
    guard persistenceStore.flush(input: input), !persistenceStore.isRecoveryWriteProtected else {
      writingPreferences.replace(previous, for: siteID)
      if !plans.isEmpty {
        publishingStore.drafts = originalDrafts
        draftList.invalidatePresentationAndTaskQueueState()
      }
      return false
    }
    return true
  }
}
