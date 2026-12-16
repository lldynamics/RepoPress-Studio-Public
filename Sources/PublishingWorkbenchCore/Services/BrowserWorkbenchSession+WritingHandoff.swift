import Combine
import Foundation
import PublishingBrowserWorkbenchCore

/// One saved writing position per workspace and site. Never store the article text or title here.
public struct WritingHandoff: Codable, Equatable, Sendable {
  public static let didChange = Notification.Name("RepoPress.WritingHandoff.didChange")
  public let draftID: UUID
  public let version: String
  public let deviceName: String
  public let deviceID: String
  public let savedAt: Date
  public let fromBrowser: Bool
  public let caret: Int

  // Empty NSRanges can bridge to Swift even in the middle of a surrogate pair.
  // Check the UTF-16 boundary explicitly before slicing or restoring the caret.
  private static func validBoundary(_ offset: Int, in text: NSString) -> Bool {
    guard offset >= 0, offset <= text.length else { return false }
    guard offset > 0, offset < text.length else { return true }
    let unit = text.character(at: offset)
    if (0xDC00...0xDFFF).contains(unit) { return false }
    return unit != 10 || text.character(at: offset - 1) != 13
  }

  // The browser's textarea represents both CRLF and CR as a single LF.
  static func browserCaret(_ native: Int, in body: String) -> Int? {
    let text = body as NSString
    guard validBoundary(native, in: text) else { return nil }
    guard body.utf8.contains(13) else { return native }
    return text.substring(to: native).replacingOccurrences(of: "\r\n", with: "\n").utf16.count
  }

  public func nativeCaret(in body: String) -> Int? {
    guard caret >= 0, caret <= body.utf16.count else { return nil }
    var location = caret
    if body.utf8.contains(13) {
      let text = body as NSString
      var index = 0
      while index < location && index + 1 < text.length {
        if text.character(at: index) == 13, text.character(at: index + 1) == 10 {
          location += 1
          index += 1
        }
        index += 1
      }
    }
    guard Self.validBoundary(location, in: body as NSString) else { return nil }
    return location
  }

  var browserFields: [String: Any] {
    [
      "id": draftID.uuidString, "version": version, "caret": caret,
      "deviceID": deviceID, "deviceName": deviceName, "savedAt": savedAt.ISO8601Format(),
    ]
  }
}

extension WorkbenchStore {
  public var nativeWritingHandoffChanges: AnyPublisher<Void, Never> {
    NotificationCenter.default.publisher(for: WritingHandoff.didChange, object: self)
      .filter { ($0.userInfo?["native"] as? Bool) == true }
      .map { _ in () }
      .eraseToAnyPublisher()
  }
}

extension BrowserWorkbenchSession {
  private var handoffKey: String { "RepoPress.WritingHandoff." + recoveryScope }

  private func remember(_ position: WritingHandoff, store: WorkbenchStore) {
    guard let data = try? JSONEncoder().encode(position) else { return }
    collectionDefaults.set(data, forKey: handoffKey)
    NotificationCenter.default.post(
      name: WritingHandoff.didChange, object: store, userInfo: ["native": !position.fromBrowser])
  }

  func recordBrowserHandoff(
    _ response: [String: Any], caret: Any?, device: BrowserWorkbenchDeviceProfile?,
    store: WorkbenchStore
  ) {
    guard let offset = caret as? Int, optionalBoolean(caret) == nil,
      let rawID = response["id"] as? String, let id = UUID(uuidString: rawID),
      let version = response["version"] as? String, let body = response["body"] as? String,
      response["filePending"] as? Bool != true, profileID == store.activeProfileID
    else { return }
    let position = WritingHandoff(
      draftID: id, version: version, deviceName: device?.name ?? "",
      deviceID: device?.shortID ?? "", savedAt: Date(), fromBrowser: true, caret: offset)
    guard position.nativeCaret(in: body) != nil else { return }
    remember(position, store: store)
  }

  /// Invoked only after a successful, still-current explicit native save.
  public func recordNativeHandoff(draftID: UUID, body: String, caret: Int) {
    guard let store, profileID == store.activeProfileID,
      let draft = accessibleWritingOrLocalDraft(id: draftID, store: store, allowLocalDraft: true),
      body.utf8.count <= Self.bodyLimit, draft.bodyMarkdown.utf8.elementsEqual(body.utf8),
      store.draftBodyEditorBuffer(for: draftID).bodyMarkdown.utf8.elementsEqual(body.utf8),
      let offset = WritingHandoff.browserCaret(caret, in: body)
    else { return }
    remember(
      WritingHandoff(
        draftID: draftID, version: version(draft, store: store), deviceName: "Mac",
        deviceID: "", savedAt: Date(), fromBrowser: false, caret: offset),
      store: store)
  }

  public func writingHandoff(includeLocal: Bool = true) -> WritingHandoff? {
    guard let store, profileID == store.activeProfileID, enabledAreas.contains("writing"),
      let data = collectionDefaults.data(forKey: handoffKey),
      let item = try? JSONDecoder().decode(WritingHandoff.self, from: data),
      let draft = accessibleWritingOrLocalDraft(
        id: item.draftID, store: store, allowLocalDraft: includeLocal),
      item.version == version(draft, store: store),
      item.nativeCaret(in: draft.bodyMarkdown) != nil
    else { return nil }
    return item
  }
}
