import Foundation

/// The sheet can choose only removal IDs issued by this preview. Article
/// contents and removal boundaries never come back from the UI as edits.
package struct ContentHealthParagraphRepair: Sendable {
  package struct Removal: Identifiable, Sendable {
    package let id = UUID()
    package let line: Int
    package let paragraph: String
    fileprivate let range: NSRange
  }

  package struct Article: Identifiable, Sendable {
    package let id: UUID
    package let title: String
    package let path: String
    package let removals: [Removal]
    fileprivate let baseline: DraftOperationBaseline

    fileprivate func removing(_ selection: Set<UUID>) -> String? {
      let source = baseline.draft.bodyMarkdown as NSString
      var output = ""
      var start = 0
      for removal in removals where selection.contains(removal.id) {
        output += source.substring(
          with: NSRange(location: start, length: removal.range.location - start))
        start = NSMaxRange(removal.range)
      }
      guard start > 0 else { return nil }
      return output + source.substring(from: start)
    }
  }

  package enum Outcome: Equatable, Sendable {
    case stale
    case recoveryUnavailable
    case saveFailed
    case applied(articles: Int, paragraphs: Int)
  }

  package let articles: [Article]
  fileprivate let profileID: UUID
  fileprivate let version: Int

  fileprivate static func review(_ baseline: DraftOperationBaseline, profile: SiteProfile)
    -> Article?
  {
    let draft = baseline.draft
    let source = draft.bodyMarkdown as NSString
    var removals: [Removal] = []
    let issues = EditorialPreflight.issues(in: draft.bodyMarkdown) { line, previous, repeated in
      // The hint ignores edge whitespace. A removal must be byte-identical,
      // including Markdown hard breaks, indentation and internal line endings.
      let text = source.substring(with: repeated)
      guard source.substring(with: previous).utf8.elementsEqual(text.utf8) else { return }
      // Keep the separator after this copy, including any final newline.
      let start = NSMaxRange(previous)
      removals.append(
        Removal(
          line: line, paragraph: text,
          range: NSRange(location: start, length: NSMaxRange(repeated) - start)))
    }
    guard !removals.isEmpty,
      !issues.contains(where: { $0.ruleID == ContentHealthRuleID.mergeConflict.rawValue }),
      let issue = issues.first(where: {
        $0.ruleID == ContentHealthRuleID.duplicateParagraph.rawValue
      }),
      !ContentHealthSuppressionPolicy.isSuppressed(issue, draft: draft, profile: profile)
    else { return nil }
    return Article(
      id: draft.id, title: draft.title, path: profile.markdownPath(for: draft),
      removals: removals, baseline: baseline)
  }
}

extension WorkbenchStore {
  package func reviewRepeatedParagraphs(
    in draftIDs: Set<UUID>, profileID: UUID, expectedVersion: Int
  ) async -> ContentHealthParagraphRepair? {
    guard activeProfileID == profileID, contentHealthSnapshotVersion == expectedVersion else {
      return nil
    }
    let profile = activeProfile
    let inputs = visibleDrafts.compactMap { draft -> DraftOperationBaseline? in
      guard draftIDs.contains(draft.id), !privateContentDisplay(for: draft).isMasked else {
        return nil
      }
      let buffer = draftBodyEditorBuffer(for: draft.id)
      guard !buffer.isDirty, buffer.bodyMarkdown.utf8.elementsEqual(draft.bodyMarkdown.utf8) else {
        return nil
      }
      return DraftOperationBaseline(draft: draft, bodyRevision: buffer.revision)
    }
    let task = Task.detached(priority: .userInitiated) {
      var articles: [ContentHealthParagraphRepair.Article] = []
      for input in inputs {
        if Task.isCancelled { break }
        if let article = ContentHealthParagraphRepair.review(input, profile: profile) {
          articles.append(article)
        }
      }
      return articles
    }
    let articles = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    guard !Task.isCancelled, activeProfileID == profileID,
      contentHealthSnapshotVersion == expectedVersion,
      articles.allSatisfy({ canRepairParagraphs(in: $0) })
    else { return nil }
    return ContentHealthParagraphRepair(
      articles: articles, profileID: profileID, version: expectedVersion)
  }

  private func canRepairParagraphs(in article: ContentHealthParagraphRepair.Article) -> Bool {
    guard let draft = draft(for: article.id), draft.belongs(toSiteProfileID: activeProfileID),
      !privateContentDisplay(for: draft).isMasked,
      draftStillMatchesOperationBaseline(article.baseline)
    else { return false }
    let original = article.baseline.draft.bodyMarkdown.utf8
    return draft.bodyMarkdown.utf8.elementsEqual(original)
      && draftBodyEditorBuffer(for: article.id).bodyMarkdown.utf8.elementsEqual(original)
  }

  package func applyRepeatedParagraphRepair(
    _ plan: ContentHealthParagraphRepair, selected: Set<UUID>
  ) -> ContentHealthParagraphRepair.Outcome {
    guard !selected.isEmpty, plan.profileID == activeProfileID,
      plan.version == contentHealthSnapshotVersion,
      selected.isSubset(of: Set(plan.articles.flatMap { $0.removals.map(\.id) }))
    else { return .stale }

    let edits = plan.articles.compactMap { article in
      article.removing(selected).map { (article: article, replacement: $0) }
    }
    guard edits.allSatisfy({ canRepairParagraphs(in: $0.article) }) else { return .stale }
    let ids = Set(edits.map { $0.article.id })
    guard !isPersistenceRecoveryWriteProtected, flushPendingChanges(),
      prepareRetainedBatchRecoveryVersions(for: ids) != nil,
      edits.allSatisfy({ edit in
        versions(for: edit.article.id).contains {
          $0.draft.bodyMarkdown.utf8.elementsEqual(edit.article.baseline.draft.bodyMarkdown.utf8)
        }
      }), saveCurrentStateSynchronously()
    else { return .recoveryUnavailable }

    // Stay on the main actor from the last validation through every staged
    // change. Nothing is published, and a stale article rejects the batch.
    guard edits.allSatisfy({ canRepairParagraphs(in: $0.article) }) else { return .stale }
    for (index, edit) in edits.enumerated() {
      guard
        replaceDraftBody(
          edit.replacement, for: edit.article.id,
          expectedRevision: edit.article.baseline.bodyRevision
        )?.wasAccepted == true
      else {
        for prior in edits.prefix(index).reversed() {
          let baseline = prior.article.baseline
          replaceDraftBody(
            baseline.draft.bodyMarkdown, for: prior.article.id,
            expectedRevision: baseline.bodyRevision &+ 1)
        }
        return .stale
      }
    }
    guard saveCurrentStateSynchronously() else { return .saveFailed }
    return .applied(articles: edits.count, paragraphs: selected.count)
  }
}
