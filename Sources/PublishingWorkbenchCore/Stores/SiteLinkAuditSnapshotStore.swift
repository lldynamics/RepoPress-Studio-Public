import Foundation

/// Stable identity for one site-wide link projection. The generation advances
/// synchronously when link-audit inputs invalidate, so unrelated derived draft
/// mutations such as an asynchronous word-count backfill do not discard a
/// report that was calculated from the still-current Markdown and metadata.
struct SiteLinkAuditSnapshotKey: Equatable, Sendable {
  let profile: SiteProfile
  let inputGeneration: UInt64
  private let bodies: [UUID: [DraftMarkdownSnapshot]]

  init(
    profile: SiteProfile,
    inputGeneration: UInt64,
    drafts: [ArticleDraft]
  ) {
    self.profile = profile
    self.inputGeneration = inputGeneration
    // Order changes do not change links. Grouping also preserves multiple
    // occurrences of a legacy duplicate ID in their original relative order.
    var byID: [UUID: [DraftMarkdownSnapshot]] = [:]
    byID.reserveCapacity(drafts.count)
    for draft in drafts {
      byID[draft.id, default: []].append(.init(id: draft.id, markdown: draft.bodyMarkdown))
    }
    bodies = byID
  }
}

/// Main-actor cache shared by preflight, Content Health, Slug impact and site
/// maintenance. Only local link resolution is cached here; explicit online
/// probes remain an on-demand operation and never replace this deterministic
/// snapshot.
@MainActor
final class SiteLinkAuditSnapshotStore {
  private var key: SiteLinkAuditSnapshotKey?
  private var report: SiteLinkAuditReport?
  private(set) var inputGeneration: UInt64 = 0
  private(set) var replacementCount = 0

  func report(for key: SiteLinkAuditSnapshotKey) -> SiteLinkAuditReport? {
    guard self.key == key else { return nil }
    return report
  }

  func replace(_ report: SiteLinkAuditReport, for key: SiteLinkAuditSnapshotKey) {
    self.key = key
    self.report = report
    replacementCount += 1
  }

  func invalidate() {
    inputGeneration &+= 1
    key = nil
    report = nil
  }
}
