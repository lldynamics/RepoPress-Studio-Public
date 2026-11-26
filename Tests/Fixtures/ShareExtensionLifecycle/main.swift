private struct FixtureFailure: Error { let message: String }
extension IntakeStagingStore {
  static func testMixedSubscriptionMetadata(root: URL) async throws {
    let edits = IntakeUserEdits(
      customTitle: "Synthetic title", tags: ["synthetic-tag"], folderChoice: .unfiled,
      annotation: "Synthetic annotation")
    try await stage(.note(text: "Synthetic note", title: nil), edits: edits)
    let feed = IntakePayload.rssSubscription(
      url: URL(string: "https://example.com/feed.xml")!, title: nil)
    try await stage(feed, edits: edits)
    let directories = try FileManager.default.contentsOfDirectory(
      at: root.appendingPathComponent("Inbox"), includingPropertiesForKeys: nil)
    guard directories.count == 2 else { throw FixtureFailure(message: "unexpected inbox count") }
    var kinds = Set<String>()
    for directory in directories {
      let data = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
      guard let manifest = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let kind = manifest["kind"] as? String
      else { throw FixtureFailure(message: "missing kind in staged manifest") }
      kinds.insert(kind)
      if kind == "rssSubscription" {
        guard manifest["tags"] == nil, manifest["annotation"] == nil, manifest["unfiled"] == nil,
          manifest["title"] as? String == "Synthetic title"
        else { throw FixtureFailure(message: "subscription retained unsupported metadata") }
      } else if kind == "note" {
        guard manifest["tags"] as? [String] == ["synthetic-tag"],
          manifest["annotation"] as? String == "Synthetic annotation",
          manifest["unfiled"] as? Bool == true
        else { throw FixtureFailure(message: "ordinary item lost metadata") }
      }
    }
    guard kinds == ["note", "rssSubscription"] else {
      throw FixtureFailure(message: "missing kind")
    }
    let folderEdits = IntakeUserEdits(
      customTitle: nil, tags: [],
      folderChoice: .folder(id: "synthetic-id", name: "Synthetic folder"),
      annotation: nil
    ).supportedEdits(for: feed)
    guard case .folder(let id, let name) = folderEdits.folderChoice,
      id == "synthetic-id", name == "Synthetic folder"
    else { throw FixtureFailure(message: "subscription folder discarded") }
  }

  static func testCancelledStaging() async throws {
    let worker = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      try await stage(
        .note(text: "Synthetic cancellation note", title: nil),
        edits: IntakeUserEdits(
          customTitle: nil, tags: [], folderChoice: .preserveExisting, annotation: nil))
    }
    do {
      try await worker.value
      throw FixtureFailure(message: "cancelled staging completed")
    } catch is CancellationError {}
  }
}
extension IntakeLoader {
  @MainActor static func testRejectedOwnedFileCleanup(root: URL) throws {
    let file = root.appendingPathComponent("synthetic.unsupported")
    try Data("synthetic".utf8).write(to: file)
    do { _ = try filePayload(from: file, suggestedName: nil, contentType: .data) } catch {}
    if FileManager.default.fileExists(atPath: file.path) {
      throw FixtureFailure(message: "rejected owned copy leaked")
    }
  }
}
private func testCancellationPublicationGate() throws {
  let cancelled = IntakeStagingCancellation()
  cancelled.cancel()
  var published = false
  do {
    try cancelled.commit { published = true }
    throw FixtureFailure(message: "cancelled gate allowed publication")
  } catch is CancellationError {}
  guard !published else { throw FixtureFailure(message: "cancelled gate ran closure") }
  let successful = IntakeStagingCancellation()
  try successful.commit { published = true }
  successful.cancel()
  guard published else { throw FixtureFailure(message: "completed publication lost") }
}

@main struct ShareLifecycleFixture {
  static func main() async throws {
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHARE_SYNTHETIC_ROOT"]!)
    var failures = 0
    do {
      try await IntakeStagingStore.testCancelledStaging()
      print("PASS cancelled staging")
    } catch {
      failures += 1
      print("FAIL cancelled staging: \(error)")
    }
    do {
      try IntakeLoader.testRejectedOwnedFileCleanup(root: root)
      print("PASS rejected copy cleanup")
    } catch {
      failures += 1
      print("FAIL rejected copy cleanup: \(error)")
    }
    do {
      try testCancellationPublicationGate()
      print("PASS atomic cancellation gate")
    } catch {
      failures += 1
      print("FAIL atomic cancellation gate: \(error)")
    }
    do {
      try await IntakeStagingStore.testMixedSubscriptionMetadata(root: root)
      print("PASS mixed subscription metadata")
    } catch {
      failures += 1
      print("FAIL mixed subscription metadata: \(error)")
    }
    if failures > 0 { exit(1) }
  }
}
