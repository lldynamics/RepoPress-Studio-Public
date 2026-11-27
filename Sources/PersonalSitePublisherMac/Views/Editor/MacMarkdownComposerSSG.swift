import Foundation
import PublishingDomainContracts
import PublishingWorkbenchCore
import SwiftUI

struct MarkdownComposerSSGDerivedDataKey: Hashable {
  let bodyRevision: UInt64
  let draftID: UUID
  let siteProfileID: UUID
  let title: String
  let slug: String
  let customSnippets: [MarkdownSnippet]
}

struct MarkdownComposerSSGDerivedData: Sendable {
  let key: MarkdownComposerSSGDerivedDataKey?
  let snippets: [MarkdownSnippet]
  let occurrences: [MarkdownSSGComponentOccurrence]
  let hasGalleryArrangementCandidates: Bool

  static let empty = Self(
    key: nil, snippets: [], occurrences: [], hasGalleryArrangementCandidates: false)

  static func make(
    key: MarkdownComposerSSGDerivedDataKey,
    draft: ArticleDraft,
    customSnippets: [MarkdownSnippet]
  ) -> Self {
    let snippets = MarkdownSnippetLibraryService.availableSnippets(
      for: draft.siteProfileID,
      customSnippets: customSnippets
    ).map { snippet in
      var expanded = snippet
      expanded.markdown = MarkdownSnippetLibraryService.expandedMarkdown(
        for: snippet,
        draft: draft
      )
      return expanded
    }
    return Self(
      key: key,
      snippets: snippets,
      occurrences: MarkdownSSGComponentLibraryService.occurrences(
        in: draft.bodyMarkdown
      ),
      hasGalleryArrangementCandidates: JinfangGalleryDocument.hasMinimumImages(
        2, in: draft.bodyMarkdown)
    )
  }
}

extension MacMarkdownComposerView {
  var markdownSSGDerivedDataKey: MarkdownComposerSSGDerivedDataKey {
    MarkdownComposerSSGDerivedDataKey(
      bodyRevision: editorBodyRevision,
      draftID: draft.id,
      siteProfileID: draft.siteProfileID,
      title: draft.title,
      slug: draft.slug,
      customSnippets: editorState.customMarkdownSnippets
    )
  }

  var markdownSSGSnippets: [MarkdownSnippet] {
    guard markdownSSGDerivedData.key == markdownSSGDerivedDataKey else { return [] }
    return markdownSSGDerivedData.snippets
  }

  var markdownSSGComponentOccurrences: [MarkdownSSGComponentOccurrence] {
    guard markdownSSGDerivedData.key == markdownSSGDerivedDataKey else { return [] }
    return markdownSSGDerivedData.occurrences
  }

  @MainActor
  func refreshMarkdownSSGDerivedData(
    for key: MarkdownComposerSSGDerivedDataKey
  ) async {
    do {
      try await Task.sleep(
        for: MarkdownEditorAutomationPolicy.automaticWorkIdleDelay
      )
    } catch {
      return
    }
    guard !Task.isCancelled else { return }

    let requestedDraft = previewDraft
    let derivedData = await Task.detached(priority: .utility) {
      MarkdownComposerSSGDerivedData.make(
        key: key,
        draft: requestedDraft,
        customSnippets: key.customSnippets
      )
    }.value

    guard !Task.isCancelled, markdownSSGDerivedDataKey == key else { return }
    markdownSSGDerivedData = derivedData
  }

  func handleAutomaticSSGSnippetShortcut(_ candidate: MarkdownCompletionCandidate) {
    Task { @MainActor in
      guard !isFrontMatterSelection,
        MarkdownCursorCompletionService().edit(
          applying: candidate,
          in: editorBody
        ) != nil
      else {
        return
      }
      applyMarkdownCompletion(candidate)
    }
  }

  func focusSSGComponentOccurrence(_ occurrence: MarkdownSSGComponentOccurrence) {
    guard requireBodyEditingContext() else { return }
    selectedRange = occurrence.sourceRange
    markdownTextFocusRequest = MarkdownTextFocusRequest(
      id: UUID(),
      selectedRange: occurrence.sourceRange
    )
    selectionActionMessage = String(
      localized: "已定位到第 \(Int(occurrence.lineNumber)) 行的\(occurrence.title)。")
  }

  @ViewBuilder
  var galleryArrangementEntry: some View {
    if supportsGalleryArrangement {
      JinfangGalleryArrangementButton(
        draftID: draft.id,
        isEnabled: frontMatterIssue == nil && editorEditRequest == nil
          && attachmentImportTask == nil,
        makeSession: makeGalleryEditorSession,
        onApply: { session in await session.apply() },
        onPreview: { id in
          guard draft.id == id else { return }
          externalBrowserPreviewCoordinator.openCurrentArticle(for: id)
        }
      )
      .externalBrowserPreviewPresentation(coordinator: externalBrowserPreviewCoordinator)
    }
  }

  private var supportsGalleryArrangement: Bool {
    guard !draft.isGeneralDraft, draft.belongs(toSiteProfileID: activeProfile.id) else {
      return false
    }
    let markdownPath = activeProfile.markdownPath(for: draft)
    if markdownPath.hasPrefix(activeProfile.contentRoot + "/gallery/")
      || markdownPath.contains("/gallery/")
    {
      return true
    }
    guard markdownSSGDerivedData.key == markdownSSGDerivedDataKey else { return false }
    return markdownSSGDerivedData.hasGalleryArrangementCandidates
  }

  private func makeGalleryEditorSession() -> JinfangGalleryEditorSession? {
    guard supportsGalleryArrangement, frontMatterIssue == nil, editorEditRequest == nil,
      attachmentImportTask == nil,
      editorSessionState.commandTarget.flushPendingWrites(for: draft.id),
      editorSessionState.invalidFrontMatterBaseBodyMarkdown == nil,
      store.draft(for: draft.id)?.editorMetadataRevision == draft.editorMetadataRevision
    else { return nil }
    let buffer = store.draftBodyEditorBuffer(for: draft.id)
    guard buffer.bodyMarkdown.utf8.elementsEqual(editorBody.utf8),
      editorSessionState.liveBodyMarkdown.utf8.elementsEqual(editorBody.utf8),
      editorSessionState.liveBodyRevision == buffer.revision
    else { return nil }
    var source = previewDraft
    source.bodyMarkdown = editorBody
    let fileStore = store.managedAttachmentFileStore
    let profile = activeProfile
    let sourcePath = profile.markdownPath(for: source)
    return JinfangGalleryEditorSession(
      snapshot: JinfangGalleryEditorSnapshot(
        draftID: source.id, title: source.title, bodyMarkdown: source.bodyMarkdown,
        bodyRevision: buffer.revision, editorMetadataRevision: source.editorMetadataRevision),
      originalAttachments: source.attachments,
      repositoryRootURL: profile.resolvedLocalRepositoryRootURL,
      sourcePath: sourcePath,
      publicRoute: SiteArticleURLResolver().relativeWebPath(
        from: sourcePath,
        siteKind: profile.siteKind
      ),
      importAttachment: { url, reservedAttachments in
        var reservation = source
        reservation.attachments = reservedAttachments
        return try await store.makeAttachment(from: url, draft: reservation, fileStore: fileStore)
      },
      validateAttachments: { attachments, reservedAttachments in
        var reservation = source
        reservation.attachments = reservedAttachments
        try store.validateImportedImageAttachments(attachments, for: reservation)
      },
      pathConflictError: { ImageWorkbenchError.conflictingImagePath($0) },
      discardAttachments: { attachments in
        discardManagedAttachments(attachments, fileStore: fileStore)
      },
      applyChanges: { snapshot, body, attachments in
        await applyGalleryArrangement(
          body: body, attachments: attachments, source: source, profile: profile, snapshot: snapshot
        )
      }
    )
  }

  private func applyGalleryArrangement(
    body: String, attachments: [DraftAttachment], source: ArticleDraft, profile: SiteProfile,
    snapshot: JinfangGalleryEditorSnapshot
  ) async -> Bool {
    guard draft.id == source.id, activeProfile == profile,
      frontMatterIssue == nil, editorSessionState.invalidFrontMatterBaseBodyMarkdown == nil,
      editorSessionState.commandTarget.flushPendingWrites(for: draft.id),
      snapshot.matches(
        draftID: draft.id, bodyMarkdown: editorBody, bodyRevision: editorBodyRevision,
        editorMetadataRevision: draft.editorMetadataRevision)
    else { return false }
    if body.utf8.elementsEqual(editorBody.utf8), attachments.isEmpty { return true }
    let insertionSnapshot = MarkdownComposerAttachmentInsertionSnapshot(
      bodyMarkdown: snapshot.bodyMarkdown, selectedRange: snapshot.fullBodyRange,
      bodyRevision: snapshot.bodyRevision, editorMetadataRevision: snapshot.editorMetadataRevision)
    guard
      await applyAttachmentInsertion(
        sourceDraft: source, snapshot: insertionSnapshot,
        attachments: attachments, requiresUniqueAttachmentPaths: true,
        markdown: body
      ) != nil
    else { return false }
    selectionActionMessage = String(localized: "图集顺序和图注已更新，可撤销恢复。")
    EditorAccessibilityAnnouncementCenter.announce(selectionActionMessage)
    if let current = store.draft(for: draft.id) {
      store.scheduleImageWorkbenchCachesRefresh(for: current, force: true)
    }
    return true
  }
}
