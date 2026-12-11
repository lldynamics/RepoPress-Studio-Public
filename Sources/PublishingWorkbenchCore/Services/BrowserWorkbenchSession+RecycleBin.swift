import Foundation
import PublishingKnowledgeCore

extension BrowserWorkbenchSession {
  func browserRecycleBin(_ path: String, _ payload: [String: Any], _ store: WorkbenchStore)
    async throws -> [String: Any]
  {
    let library = store.knowledge
    if path == "/api/library/recycle-bin" {
      let query = (payload["query"] as? String ?? "").trimmingCharacters(
        in: .whitespacesAndNewlines)
      let inventory = try await library.recycledDocumentInventory()
      let items: [[String: Any]] = inventory.filter {
        query.isEmpty || $0.document.title.localizedCaseInsensitiveContains(query)
      }.map { entry in
        [
          "id": entry.id.uuidString, "title": entry.document.title,
          "kindName": entry.document.kind.displayName, "bytes": entry.document.sourceByteCount,
          "deletedAt": entry.deletedAt.ISO8601Format(),
          "version": String(entry.deletedAt.timeIntervalSince1970.bitPattern),
        ]
      }
      return ["items": items]
    }
    let verify: @MainActor () throws -> Void = {
      try self.requireActiveSite(store)
      try self.requireEnabled("library")
      try self.requireWritable(store)
    }
    try verify()
    guard let items = payload["items"] as? [[String: String]], !items.isEmpty else {
      throw Self.invalid
    }
    let ids = Set(items.compactMap { $0["id"].flatMap(UUID.init(uuidString:)) })
    guard ids.count == items.count else { throw Self.invalid }
    if path == "/api/library/recycle" {
      guard await library.moveToRecycleBin(ids, beforeWrite: verify) else {
        try verify()
        throw BrowserWorkbenchFailure(status: 409, message: "该资料已更新，请重新打开。")
      }
      return ["count": ids.count]
    }
    var dates: [UUID: Date] = [:]
    for item in items {
      guard let id = item["id"].flatMap(UUID.init(uuidString:)),
        let bits = item["version"].flatMap(UInt64.init), Double(bitPattern: bits).isFinite
      else { throw Self.invalid }
      dates[id] = Date(timeIntervalSince1970: Double(bitPattern: bits))
    }
    if path == "/api/library/recycle-restore" {
      guard
        await library.restoreFromRecycleBin(
          ids, deletedAt: dates, selectRestored: false, beforeWrite: verify)
      else {
        try verify()
        throw BrowserWorkbenchFailure(status: 409, message: "该资料已更新，请重新打开。")
      }
      return ["count": ids.count]
    }
    guard optionalBoolean(payload["confirmed"]) == true else { throw Self.invalid }
    var count = 0
    for (id, date) in dates {
      try verify()
      if await library.deleteDocument(id, ifRecycledAt: date, beforeWrite: verify) { count += 1 }
    }
    try verify()
    return ["count": count]
  }
}
