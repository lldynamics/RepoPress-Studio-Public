import Foundation
import PublishingDomainContracts

private struct BrowserWritingChange: Decodable {
  struct Plan: Decodable {
    let id: UUID
    let previous: ArticleWritingPlan
    let value: ArticleWritingPlan
  }

  let weekly: Int?
  let filters: [WritingSavedFilter]?
  let commands: [String]?
  let presets: [WritingAssistantPreset]?
  let plans: [Plan]?
}

extension BrowserWorkbenchSession {
  /// The caller supplies the same visibility projection used by the article
  /// list. In particular, a hidden local draft or private history cannot leak
  /// through the agenda, a series name, or a progress count.
  func sharedWritingPreferences(
    store: WorkbenchStore, drafts: [ArticleDraft], knownRevision: String? = nil
  ) throws -> [String: Any] {
    let prefs = store.writingPreferences[profileID]
    var result: [String: Any]
    if knownRevision == prefs.revision {
      // Native series, due dates and activity can change independently of
      // the shared collections. Omit unchanged saved searches and prompts.
      result = ["planUpdate": true, "revision": prefs.revision]
    } else {
      guard
        let fields = try JSONSerialization.jsonObject(
          with: JSONEncoder().encode(prefs)) as? [String: Any]
      else { throw Self.invalid }
      result = fields
    }
    var plans: [String: [String: String]] = [:]
    for draft in drafts where draft.seriesName != nil || draft.reviewDueAt != nil {
      let plan = ArticleWritingPlan(draft)
      plans[draft.id.uuidString] = ["series": plan.series, "date": plan.date]
    }
    result["plans"] = plans
    result["unit"] = "words"
    result["added"] = EditorialPlanning.progress(drafts).added
    return result
  }

  func handleWritingPreferences(_ payload: [String: Any], store: WorkbenchStore) throws
    -> [String: Any]
  {
    guard payload["siteID"] as? String == profileID.uuidString,
      payload["recoveryScope"] as? String == recoveryScope
    else { throw BrowserWorkbenchFailure(status: 412, message: "工作区已切换，请刷新。") }
    let includeLocal = wantsIncludeLocal(payload)
    let visible = visibleWritingDrafts(store, includeLocal: includeLocal)
    guard let raw = payload["changes"] else {
      return try sharedWritingPreferences(
        store: store, drafts: visible, knownRevision: payload["knownRevision"] as? String)
    }

    try requireWritable(store)
    var value = store.writingPreferences[profileID]
    guard let expected = payload["revision"] as? String, expected == value.revision else {
      throw Self.conflict
    }
    guard let changes = raw as? [String: Any], !changes.isEmpty,
      changes.keys.allSatisfy({
        ["weekly", "filters", "commands", "presets", "plans"].contains($0)
      }),
      !changes.values.contains(where: { $0 is NSNull }),
      JSONSerialization.isValidJSONObject(changes)
    else { throw Self.invalid }
    let change: BrowserWritingChange
    do {
      let data = try JSONSerialization.data(withJSONObject: changes)
      guard data.count <= 524_288 else { throw Self.invalid }
      change = try JSONDecoder().decode(BrowserWritingChange.self, from: data)
    } catch {
      throw Self.invalid
    }
    guard (change.plans?.count ?? 0) <= 128 else { throw Self.invalid }
    if let weekly = change.weekly { value.weekly = weekly }
    if let filters = change.filters { value.filters = filters }
    if let commands = change.commands { value.commands = commands }
    if let presets = change.presets { value.presets = presets }
    guard value.isValid else { throw Self.invalid }

    var plans: [UUID: ArticleWritingPlan] = [:]
    var editing: (id: UUID, version: String)?
    for item in change.plans ?? [] {
      guard plans[item.id] == nil, let draft = visible.first(where: { $0.id == item.id }) else {
        throw Self.invalid
      }
      guard ArticleWritingPlan(draft) == item.previous else { throw Self.conflict }
      guard item.value.applying(to: draft) != nil else { throw Self.invalid }
      plans[item.id] = item.value
      if payload["editingID"] as? String == item.id.uuidString {
        editing = (draft.id, version(draft, store: store))
      }
    }
    guard store.commitWritingPreferences(value, for: profileID, plans: plans) else {
      throw BrowserWorkbenchFailure(status: 503, message: "工作区未能保存写作偏好，请在 Mac 上检查保存状态。")
    }
    let updated = visibleWritingDrafts(store, includeLocal: includeLocal)
    var result = try sharedWritingPreferences(store: store, drafts: updated)
    // Rebase only an exact, previously current editor version. A body or
    // metadata change from a different editor must still produce a conflict.
    if let editing, let draft = updated.first(where: { $0.id == editing.id }) {
      result["edited"] = [
        "id": editing.id.uuidString, "before": editing.version,
        "after": version(draft, store: store),
      ]
    }
    return result
  }
}
