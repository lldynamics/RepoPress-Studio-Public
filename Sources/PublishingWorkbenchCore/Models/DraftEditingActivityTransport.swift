import Foundation
import PublishingBackupCore
import PublishingDomainContracts

/// Preserve foreign metrics as typed records. They never feed native daily
/// counters, and importing a document is never a local body-save observation.
enum DraftEditingActivityTransport {
  static func exported(_ draft: ArticleDraft) throws -> PortableEditingActivityBundle? {
    let carried =
      draft.workspaceExchangeMetadata?.editingActivity ?? PortableEditingActivityBundle()
    // A formerly private history stays redacted on a public copy.
    guard !carried.privateHistory || draft.isPrivate else { return nil }
    let counters = (draft.writingActivity ?? []).map { day in
      PortableEditingActivityRecord(
        id: PortableEditingActivityRecord.counterID(draftID: draft.id, dayKey: day.dayKey),
        kind: "daily-counter", metric: "mac-writing-unit-v1", platform: "macos",
        originDraftID: draft.id, dayKey: day.dayKey,
        inserted: day.addedWritingUnits, deleted: day.removedWritingUnits,
        revision: day.bodySaveCount, net: day.netWritingUnits)
    }
    var bundle = try carried.merging(PortableEditingActivityBundle(records: counters))
    bundle.privateHistory = carried.privateHistory || draft.isPrivate
    return bundle.records.isEmpty ? nil : bundle
  }

  static func validateCompatibility(_ drafts: [ArticleDraft]) throws {
    var records: [String: PortableEditingActivityRecord] = [:]
    func include(_ bundle: PortableEditingActivityBundle) throws {
      _ = try bundle.validated()
      for record in bundle.records {
        if let existing = records[record.id] {
          records[record.id] = try PortableEditingActivityBundle(records: [existing])
            .merging(.init(records: [record])).records.first
        } else {
          records[record.id] = record
        }
      }
    }
    for draft in drafts {
      // Validate private carried records even when export would redact them.
      if let bundle = draft.workspaceExchangeMetadata?.editingActivity { try include(bundle) }
      if let bundle = try exported(draft) { try include(bundle) }
    }
  }

  static func allDrafts(in snapshot: WorkbenchSnapshot) -> [ArticleDraft] {
    snapshot.drafts + snapshot.recycledDrafts.map(\.draft) + snapshot.draftVersions.map(\.draft)
  }

  static func containsActivity(in snapshot: WorkbenchSnapshot) -> Bool {
    allDrafts(in: snapshot).contains { $0.workspaceExchangeMetadata?.editingActivity != nil }
  }
}
