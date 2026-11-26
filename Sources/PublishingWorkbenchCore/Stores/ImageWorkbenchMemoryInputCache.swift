import Foundation

/// MainActor cache reads never inspect files. A changed workspace revision
/// rebuilds value projections once, reusing image-reference scans for unchanged
/// bodies. Explicit background refreshes remain authoritative for file changes.
@MainActor
final class ImageWorkbenchMemoryInputCache {
  private var revision: UInt64?
  private var activeProfileID: UUID?
  private var markdownInputs:
    [UUID: (body: String, references: ImageWorkbenchMarkdownReferenceSignature)] = [:]
  private var reportInputs: [UUID: ImageWorkbenchReportContentSignature] = [:]
  private var siteInputs: [ImageWorkbenchSiteSummaryContentInput] = []
  private var reportMatches: [UUID: Bool] = [:]
  private var siteMatches: Bool?
  private(set) var projectionBuildCount = 0
  private(set) var markdownScanCount = 0
  private(set) var validationCount = 0

  func reportMatches(_ baseline: ImageWorkbenchReportInputSignature, store: WorkbenchStore) -> Bool
  {
    updateInputs(from: store)
    if let result = reportMatches[baseline.draftID] { return result }
    validationCount += 1
    let result = reportInputs[baseline.draftID] == baseline.content
    reportMatches[baseline.draftID] = result
    return result
  }

  func siteMatches(_ baseline: ImageWorkbenchSiteSummaryInputSignature, store: WorkbenchStore)
    -> Bool
  {
    updateInputs(from: store)
    if let siteMatches { return siteMatches }
    validationCount += 1
    let result = siteInputs == baseline.content
    siteMatches = result
    return result
  }

  func didInstallReport(for draftID: UUID) { reportMatches[draftID] = nil }
  func didInstallSiteSummary() { siteMatches = nil }

  func validateFiles(
    for baseline: ImageWorkbenchReportInputSignature, store: WorkbenchStore
  ) async -> Bool {
    guard let draft = store.drafts.first(where: { $0.id == baseline.draftID }) else { return false }
    let profile = store.profile(for: draft)
    let current = await Task.detached(priority: .utility) {
      ImageWorkbenchReportInputSignature(draft: draft, profile: profile)
    }.value
    updateInputs(from: store)
    return !Task.isCancelled && current == baseline
      && reportInputs[baseline.draftID] == current.content
  }

  func validateFiles(
    for baseline: ImageWorkbenchSiteSummaryInputSignature, store: WorkbenchStore
  ) async -> Bool {
    let drafts = store.visibleDrafts
    let profile = store.activeProfile
    let current = await Task.detached(priority: .utility) {
      ImageWorkbenchSiteSummaryInputSignature(drafts: drafts, profile: profile)
    }.value
    updateInputs(from: store)
    return !Task.isCancelled && current == baseline && siteInputs == current.content
  }

  private func updateInputs(from store: WorkbenchStore) {
    guard revision != store.imageWorkbenchInputRevision || activeProfileID != store.activeProfileID
    else { return }
    revision = store.imageWorkbenchInputRevision
    activeProfileID = store.activeProfileID
    projectionBuildCount += 1
    reportMatches.removeAll(keepingCapacity: true)
    siteMatches = nil

    var nextMarkdownInputs = markdownInputs
    let drafts = store.drafts
    let validIDs = Set(drafts.map(\.id))
    nextMarkdownInputs = nextMarkdownInputs.filter { validIDs.contains($0.key) }
    reportInputs.removeAll(keepingCapacity: true)
    for draft in drafts {
      let references: ImageWorkbenchMarkdownReferenceSignature
      if let cached = nextMarkdownInputs[draft.id], cached.body == draft.bodyMarkdown {
        references = cached.references
      } else {
        references = ImageWorkbenchMarkdownReferenceSignature(markdown: draft.bodyMarkdown)
        markdownScanCount += 1
        nextMarkdownInputs[draft.id] = (draft.bodyMarkdown, references)
      }
      reportInputs[draft.id] = ImageWorkbenchReportContentSignature(
        draft: draft, profile: store.profile(for: draft), markdownReferences: references
      )
    }
    markdownInputs = nextMarkdownInputs
    siteInputs = store.visibleDrafts.compactMap { draft in
      guard let references = markdownInputs[draft.id]?.references else { return nil }
      return ImageWorkbenchSiteSummaryContentInput(
        title: draft.title,
        report: ImageWorkbenchReportContentSignature(
          draft: draft, profile: store.activeProfile, markdownReferences: references
        )
      )
    }
  }
}
