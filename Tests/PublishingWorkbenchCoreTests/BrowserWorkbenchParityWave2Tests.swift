import Foundation
import PublishingAICore
import PublishingDomainContracts
import PublishingMarkdownCore
import XCTest

@MainActor
final class BrowserWorkbenchParityWave2Tests: XCTestCase {
  private func expectFailureStatus(
    _ expectedStatus: Int, _ operation: () async throws -> Any,
    file: StaticString = #filePath, line: UInt = #line
  ) async {
    do {
      _ = try await operation()
      XCTFail("Expected BrowserWorkbenchFailure(\(expectedStatus))", file: file, line: line)
    } catch let failure as BrowserWorkbenchFailure {
      XCTAssertEqual(failure.status, expectedStatus, file: file, line: line)
    } catch {
      XCTFail("Unexpected error type: \(error)", file: file, line: line)
    }
  }

  private func applyTableEdit(
    _ handle: (String, [String: Any]) async throws -> [String: Any], body: String, location: Int,
    length: Int = 0,
    command: String, file: StaticString = #filePath, line: UInt = #line
  ) async throws -> (body: String, selectionLocation: Int, context: [String: Any]) {
    let response = try await handle(
      "/api/editor/table-edit",
      ["bodyMarkdown": body, "location": location, "length": length, "command": command])
    XCTAssertEqual(response["edited"] as? Bool, true, file: file, line: line)
    let replacement = try XCTUnwrap(response["replacement"] as? String, file: file, line: line)
    let range = try XCTUnwrap(response["range"] as? [String: Any], file: file, line: line)
    let rangeLocation = try XCTUnwrap(range["location"] as? Int, file: file, line: line)
    let rangeLength = try XCTUnwrap(range["length"] as? Int, file: file, line: line)
    let selection = try XCTUnwrap(response["selection"] as? [String: Any], file: file, line: line)
    let selectionLocation = try XCTUnwrap(selection["location"] as? Int, file: file, line: line)
    _ = try XCTUnwrap(selection["length"] as? Int, file: file, line: line)
    let context = try XCTUnwrap(response["context"] as? [String: Any], file: file, line: line)
    XCTAssertEqual(context["inTable"] as? Bool, true, file: file, line: line)
    let updated = (body as NSString).replacingCharacters(
      in: NSRange(location: rangeLocation, length: rangeLength), with: replacement)
    return (updated, selectionLocation, context)
  }

  func testEditorTableContextAndTableEditCommands() async throws {
    let fixture = TestWorkbenchFixture()
    let session = fixture.store.makeBrowserWorkbenchSession()

    let markdown = "Intro\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n| 3 | 4 |\n\nEnd"
    let nsMarkdown = markdown as NSString
    let firstCellLoc = nsMarkdown.range(of: "1").location

    let outside = try await session.handle(
      path: "/api/editor/table-context", payload: ["bodyMarkdown": markdown, "location": 0])
    XCTAssertEqual(outside["inTable"] as? Bool, false)

    let inside = try await session.handle(
      path: "/api/editor/table-context",
      payload: ["bodyMarkdown": markdown, "location": firstCellLoc])
    XCTAssertEqual(inside["inTable"] as? Bool, true)
    XCTAssertEqual(inside["rowIndex"] as? Int, 2)
    XCTAssertEqual(inside["columnIndex"] as? Int, 0)
    XCTAssertEqual(inside["isSeparatorRow"] as? Bool, false)
    XCTAssertEqual(inside["canDeleteRow"] as? Bool, true)
    XCTAssertEqual(inside["canDeleteColumn"] as? Bool, true)
    XCTAssertEqual(inside["canMoveRowUp"] as? Bool, false)
    XCTAssertEqual(inside["canMoveRowDown"] as? Bool, true)
    XCTAssertEqual(inside["canMoveColumnLeft"] as? Bool, false)
    XCTAssertEqual(inside["canMoveColumnRight"] as? Bool, true)

    // Omitted bodyMarkdown falls back to draftID.
    let created = try await session.handle(path: "/api/create", payload: ["title": "Table Draft"])
    let draftID = try XCTUnwrap(created["id"] as? String)
    let version = try XCTUnwrap(created["version"] as? String)
    _ = try await session.handle(
      path: "/api/save", payload: ["id": draftID, "version": version, "body": markdown])
    let fallbackCtx = try await session.handle(
      path: "/api/editor/table-context", payload: ["draftID": draftID, "location": firstCellLoc])
    XCTAssertEqual(fallbackCtx["inTable"] as? Bool, true)
    XCTAssertEqual(fallbackCtx["rowIndex"] as? Int, 2)

    // Invalid bounds return 400.
    for invalid: [String: Any] in [
      ["bodyMarkdown": markdown, "location": -1],
      ["bodyMarkdown": markdown, "location": nsMarkdown.length + 1],
      ["bodyMarkdown": markdown, "location": 0, "length": -1],
      ["bodyMarkdown": markdown, "location": nsMarkdown.length, "length": 1],
    ] {
      await expectFailureStatus(400) {
        try await session.handle(path: "/api/editor/table-context", payload: invalid)
      }
    }

    // Non-table cursor returns edited == false; unknown command returns 400.
    let noEdit = try await session.handle(
      path: "/api/editor/table-edit",
      payload: ["bodyMarkdown": markdown, "location": 0, "command": "format"])
    XCTAssertEqual(noEdit["edited"] as? Bool, false)
    await expectFailureStatus(400) {
      try await session.handle(
        path: "/api/editor/table-edit",
        payload: ["bodyMarkdown": markdown, "location": firstCellLoc, "command": "unknownCmd"])
    }

    var state = try await applyTableEdit(
      session.handle, body: markdown, location: firstCellLoc, command: "insertRowBelow")
    XCTAssertEqual(state.context["rowIndex"] as? Int, 3)

    state = try await applyTableEdit(
      session.handle, body: state.body, location: state.selectionLocation, command: "insertRowAbove"
    )
    XCTAssertEqual(state.context["rowIndex"] as? Int, 3)

    state = try await applyTableEdit(
      session.handle, body: state.body, location: state.selectionLocation,
      command: "insertColumnAfter")
    XCTAssertEqual(state.context["columnIndex"] as? Int, 1)

    state = try await applyTableEdit(
      session.handle, body: state.body, location: state.selectionLocation,
      command: "insertColumnBefore")
    XCTAssertEqual(state.context["columnIndex"] as? Int, 1)

    state = try await applyTableEdit(
      session.handle, body: state.body, location: state.selectionLocation, command: "alignCenter")
    XCTAssertEqual(state.context["columnAlignment"] as? String, "center")

    // Move and delete operations on a 2x2 data table.
    state = try await applyTableEdit(
      session.handle, body: markdown, location: firstCellLoc, command: "moveRowDown")
    XCTAssertEqual(state.context["rowIndex"] as? Int, 3)

    state = try await applyTableEdit(
      session.handle, body: state.body, location: state.selectionLocation, command: "moveRowUp")
    XCTAssertEqual(state.context["rowIndex"] as? Int, 2)

    state = try await applyTableEdit(
      session.handle, body: state.body, location: state.selectionLocation,
      command: "moveColumnRight")
    XCTAssertEqual(state.context["columnIndex"] as? Int, 1)

    state = try await applyTableEdit(
      session.handle, body: state.body, location: state.selectionLocation, command: "moveColumnLeft"
    )
    XCTAssertEqual(state.context["columnIndex"] as? Int, 0)

    state = try await applyTableEdit(
      session.handle, body: state.body, location: state.selectionLocation, command: "deleteRow")
    XCTAssertEqual(state.context["rowIndex"] as? Int, 2)

    state = try await applyTableEdit(
      session.handle, body: state.body, location: state.selectionLocation, command: "deleteColumn")
    XCTAssertEqual(state.context["canDeleteColumn"] as? Bool, false)

    // Navigation and format commands.
    let headerALoc = nsMarkdown.range(of: "A").location
    state = try await applyTableEdit(
      session.handle, body: markdown, location: headerALoc, command: "navigateForward")
    XCTAssertEqual(state.context["columnIndex"] as? Int, 1)

    state = try await applyTableEdit(
      session.handle, body: state.body, location: state.selectionLocation,
      command: "navigateBackward")
    XCTAssertEqual(state.context["columnIndex"] as? Int, 0)

    let unformatted = "|Name|Score|\n|:---|---:|\n|Ada|9|"
    let adaLoc = (unformatted as NSString).range(of: "Ada").location
    state = try await applyTableEdit(
      session.handle, body: unformatted, location: adaLoc, command: "format")
    XCTAssertEqual(state.body, "| Name | Score |\n| :--- | ----: |\n| Ada  | 9     |")
  }

  func testAIStreamingBudgetAndPromptTemplates() async throws {
    let streamingTransport = StubStreamingAIChatTransport(chunks: ["Hello ", "world"])
    let streamingFixture = try TestWorkbenchFixture.makeAI(transport: streamingTransport)

    var emittedEvents: [(event: String, payload: [String: Any])] = []
    let session = streamingFixture.store.makeBrowserWorkbenchSession(
      emitEvent: { event, payload in emittedEvents.append((event, payload)) })
    let draftID = try XCTUnwrap(streamingFixture.store.drafts.first?.id.uuidString)

    // Draft-scoped streaming chat.
    let draftStream = try await session.handle(
      path: "/api/ai/chat",
      payload: [
        "draftID": draftID, "prompt": "Polish opening", "stream": true, "streamID": "stream-1",
      ])
    XCTAssertEqual(draftStream["streamed"] as? Bool, true)
    XCTAssertEqual(draftStream["streamID"] as? String, "stream-1")
    XCTAssertEqual(draftStream["reply"] as? String, "Hello world")

    let draftStreamEvents = emittedEvents.filter {
      $0.event == "ai-stream" && ($0.payload["streamID"] as? String) == "stream-1"
    }
    let draftDeltas = draftStreamEvents.filter { ($0.payload["kind"] as? String) == "delta" }
    XCTAssertFalse(draftDeltas.isEmpty)
    XCTAssertEqual(
      draftDeltas.compactMap { $0.payload["delta"] as? String }.joined(), "Hello world")
    XCTAssertTrue(draftDeltas.allSatisfy { $0.payload["content"] == nil })
    let draftDone = try XCTUnwrap(
      draftStreamEvents.first { ($0.payload["kind"] as? String) == "done" })
    XCTAssertEqual(draftDone.payload["reply"] as? String, "Hello world")

    // General streaming chat.
    let generalStream = try await session.handle(
      path: "/api/ai/chat",
      payload: ["prompt": "Brainstorm angles", "stream": true, "streamID": "stream-2"])
    XCTAssertEqual(generalStream["streamed"] as? Bool, true)
    XCTAssertEqual(generalStream["streamID"] as? String, "stream-2")
    XCTAssertEqual(generalStream["reply"] as? String, "Hello world")
    let generalEvents = emittedEvents.filter {
      $0.event == "ai-stream" && ($0.payload["streamID"] as? String) == "stream-2"
    }
    XCTAssertTrue(generalEvents.contains { ($0.payload["kind"] as? String) == "delta" })
    XCTAssertTrue(generalEvents.contains { ($0.payload["kind"] as? String) == "done" })

    // Invalid non-bool stream throws 400.
    await expectFailureStatus(400) {
      try await session.handle(path: "/api/ai/chat", payload: ["prompt": "Hello", "stream": "yes"])
    }

    // Non-streaming transport triggers streamingUnsupported fallback cleanly.
    let fallbackTransport = StubNonStreamingAIChatTransport(reply: "Fallback reply")
    let fallbackFixture = try TestWorkbenchFixture.makeAI(transport: fallbackTransport)
    var fallbackEvents: [(event: String, payload: [String: Any])] = []
    let fallbackSession = fallbackFixture.store.makeBrowserWorkbenchSession(
      emitEvent: { event, payload in fallbackEvents.append((event, payload)) })
    let fallbackResponse = try await fallbackSession.handle(
      path: "/api/ai/chat",
      payload: ["prompt": "Fallback check", "stream": true, "streamID": "stream-fallback"])
    XCTAssertEqual(fallbackResponse["streamed"] as? Bool, false)
    XCTAssertEqual(fallbackResponse["streamID"] as? String, "stream-fallback")
    XCTAssertEqual(fallbackResponse["reply"] as? String, "Fallback reply")
    let fallbackDone = try XCTUnwrap(
      fallbackEvents.first {
        $0.event == "ai-stream"
          && ($0.payload["streamID"] as? String) == "stream-fallback"
          && ($0.payload["kind"] as? String) == "done"
      })
    XCTAssertEqual(fallbackDone.payload["fallback"] as? Bool, true)
    XCTAssertEqual(fallbackDone.payload["content"] as? String, "Fallback reply")

    // Budget endpoint.
    let budget = try await session.handle(
      path: "/api/ai/budget",
      payload: ["draftID": draftID, "prompt": "Summarize key takeaways", "selectedText": "budget"])
    XCTAssertEqual(budget["model"] as? String, "stub-model")
    XCTAssertEqual(budget["grade"] as? String, "standard")
    XCTAssertGreaterThan(try XCTUnwrap(budget["characterCount"] as? Int), 0)
    XCTAssertGreaterThan(try XCTUnwrap(budget["estimatedTokens"] as? Int), 0)
    XCTAssertGreaterThan(try XCTUnwrap(budget["maxContextTokens"] as? Int), 0)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(budget["usageRatio"] as? Double), 0)
    XCTAssertNotNil(budget["warning"] as? Bool)

    // Templates endpoint: scopes, query filtering, and invalid scope 400.
    let allTemplates = try await session.handle(
      path: "/api/ai/templates", payload: ["scope": "all"])
    XCTAssertEqual(allTemplates["scope"] as? String, "all")
    let allSections = try XCTUnwrap(allTemplates["promptSections"] as? [[String: Any]])
    let allSpotlight = try XCTUnwrap(allTemplates["spotlightActions"] as? [[String: Any]])
    XCTAssertFalse(allSections.isEmpty)
    XCTAssertFalse(allSpotlight.isEmpty)

    let writingTemplates = try await session.handle(
      path: "/api/ai/templates", payload: ["scope": "writing"])
    XCTAssertEqual(writingTemplates["scope"] as? String, "writing")
    let writingSections = try XCTUnwrap(writingTemplates["promptSections"] as? [[String: Any]])
    XCTAssertFalse(writingSections.isEmpty)
    XCTAssertLessThanOrEqual(writingSections.count, allSections.count)

    let editingTemplates = try await session.handle(
      path: "/api/ai/templates", payload: ["scope": "editing"])
    XCTAssertEqual(editingTemplates["scope"] as? String, "editing")
    XCTAssertFalse((try XCTUnwrap(editingTemplates["promptSections"] as? [[String: Any]])).isEmpty)

    let firstTitle = try XCTUnwrap(allSpotlight.first?["title"] as? String)
    let filtered = try await session.handle(
      path: "/api/ai/templates", payload: ["scope": "all", "query": firstTitle])
    XCTAssertFalse((try XCTUnwrap(filtered["spotlightActions"] as? [[String: Any]])).isEmpty)

    let emptyQuery = try await session.handle(
      path: "/api/ai/templates", payload: ["scope": "all", "query": "zzz-unmatched-prompt-query"])
    XCTAssertTrue((try XCTUnwrap(emptyQuery["promptSections"] as? [[String: Any]])).isEmpty)
    XCTAssertTrue((try XCTUnwrap(emptyQuery["spotlightActions"] as? [[String: Any]])).isEmpty)

    await expectFailureStatus(400) {
      try await session.handle(path: "/api/ai/templates", payload: ["scope": "invalid"])
    }
  }

  func testCreateTranslationDraftAndMediaAudit() async throws {
    let fixture = TestWorkbenchFixture()
    let store = fixture.store
    let session = store.makeBrowserWorkbenchSession()

    let sourceID = try XCTUnwrap(store.selectedDraftID)
    var source = try XCTUnwrap(store.draft(for: sourceID))
    let coverID = UUID()
    let coverAttachment = DraftAttachment(
      id: coverID, originalFilename: "cover.png", relativePublishPath: "/images/cover.png",
      repositoryPath: "static/images/cover.png", byteSize: 128)
    source.title = "原始中文标题"
    source.slug = "hello-post"
    source.summary = "Source summary"
    source.tags = ["swift", "mac"]
    source.categories = ["engineering"]
    source.authors = ["Alice"]
    source.attachments = [coverAttachment]
    source.coverAttachmentID = coverID
    source.bodyMarkdown = "Source markdown body"
    XCTAssertTrue(store.updateDraftFromEditor(source))

    for invalid: [String: Any] in [
      ["id": sourceID.uuidString],
      ["id": sourceID.uuidString, "targetLanguage": "   "],
      ["id": sourceID.uuidString, "targetLanguage": 123],
    ] {
      await expectFailureStatus(400) {
        try await session.handle(path: "/api/create-translation", payload: invalid)
      }
    }

    let translated = try await session.handle(
      path: "/api/create-translation", payload: ["id": sourceID.uuidString, "targetLanguage": "en"])
    let translatedIDString = try XCTUnwrap(translated["id"] as? String)
    XCTAssertNotEqual(translatedIDString, sourceID.uuidString)
    let translatedID = try XCTUnwrap(UUID(uuidString: translatedIDString))
    XCTAssertEqual(store.draft(for: translatedID)?.isPrivate, false)
    XCTAssertEqual(store.selectedDraftID, sourceID)
    XCTAssertEqual(translated["slug"] as? String, "hello-post-en")
    XCTAssertEqual(translated["title"] as? String, "[en] 原始中文标题")
    XCTAssertEqual(translated["summary"] as? String, "Source summary")
    XCTAssertEqual(translated["tags"] as? [String], ["swift", "mac"])
    XCTAssertEqual(translated["categories"] as? [String], ["engineering"])
    XCTAssertEqual(translated["authors"] as? [String], ["Alice"])
    XCTAssertEqual(translated["body"] as? String, "Source markdown body")
    XCTAssertEqual(translated["coverAttachmentID"] as? String, coverID.uuidString)
    XCTAssertEqual(store.draft(for: translatedID)?.attachments, [coverAttachment])
    XCTAssertEqual(store.draft(for: translatedID)?.translationLink?.sourceDraftID, sourceID)

    let reopened = try await session.handle(
      path: "/api/open", payload: ["id": translatedIDString])
    let savePayload: [String: Any] = [
      "id": translatedIDString, "version": try XCTUnwrap(reopened["version"] as? String),
      "body": "Translated body", "coverAttachmentID": coverID.uuidString,
    ]
    let exported = try await session.handle(path: "/api/export-markdown", payload: savePayload)
    XCTAssertTrue((try XCTUnwrap(exported["markdown"] as? String)).contains("Translated body"))
    let saved = try await session.handle(path: "/api/save", payload: savePayload)
    XCTAssertEqual(saved["body"] as? String, "Translated body")
    XCTAssertEqual(saved["coverAttachmentID"] as? String, coverID.uuidString)

    let draftCount = store.drafts.count
    await expectFailureStatus(409) {
      try await session.handle(
        path: "/api/create-translation",
        payload: ["id": sourceID.uuidString, "targetLanguage": "en"])
    }
    XCTAssertEqual(store.drafts.count, draftCount)

    // Private source draft returns 404.
    let privateID = store.createDraftWithoutChangingSelection()
    var privateSource = try XCTUnwrap(store.draft(for: privateID))
    privateSource.title = "Secret Source"
    privateSource.slug = "secret-source"
    privateSource.visibility = .private
    XCTAssertTrue(store.updateDraftFromEditor(privateSource))
    await expectFailureStatus(404) {
      try await session.handle(
        path: "/api/create-translation",
        payload: ["id": privateID.uuidString, "targetLanguage": "en"])
    }

    // Read-only / recovery state rejects translation creation with 409.
    fixture.setPreparingSafeTermination(true)
    defer { fixture.setPreparingSafeTermination(false) }
    XCTAssertFalse(store.acceptsDraftEditorWrites)
    await expectFailureStatus(409) {
      try await session.handle(
        path: "/api/create-translation",
        payload: ["id": sourceID.uuidString, "targetLanguage": "ja"])
    }
    fixture.setPreparingSafeTermination(false)

    // Media audit with temp site repo, orphan asset, visible broken ref, and private broken ref.
    let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "BrowserParityWave2Media-\(UUID().uuidString)", isDirectory: true)
    defer { do { try FileManager.default.removeItem(at: rootURL) } catch {} }
    let imagesDir = rootURL.appendingPathComponent("static/images", isDirectory: true)
    let postsDir = rootURL.appendingPathComponent("content/posts", isDirectory: true)
    try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: postsDir, withIntermediateDirectories: true)
    try Data([1, 2, 3, 4, 5]).write(to: imagesDir.appendingPathComponent("used.png"))
    try Data([1, 2, 3, 4, 5, 6, 7]).write(to: imagesDir.appendingPathComponent("orphan.png"))

    let visibleBody = "![used](/images/used.png)\n![broken](/images/missing.png)"
    let privateBody = "![secret](/images/secret-missing.png)"
    try visibleBody.write(
      to: postsDir.appendingPathComponent("visible.md"), atomically: true, encoding: .utf8)
    try privateBody.write(
      to: postsDir.appendingPathComponent("secret.md"), atomically: true, encoding: .utf8)

    let mediaAudit = try TestWorkbenchFixture.makeMediaAudit(
      repositoryRoot: rootURL, visibleBody: visibleBody, privateBody: privateBody)
    let auditSession = mediaAudit.fixture.store.makeBrowserWorkbenchSession()
    let audit = try await auditSession.handle(path: "/api/media/audit", payload: [:])
    XCTAssertEqual(audit["totalAssetCount"] as? Int, 2)
    XCTAssertEqual((audit["totalBytes"] as? NSNumber)?.int64Value, 12)
    XCTAssertEqual(audit["orphanedCount"] as? Int, 1)
    XCTAssertEqual(audit["orphanedPaths"] as? [String], ["static/images/orphan.png"])

    let brokenRefs = try XCTUnwrap(audit["brokenReferences"] as? [[String: Any]])
    XCTAssertTrue(
      brokenRefs.contains {
        ($0["draftID"] as? String) == mediaAudit.visibleDraftID.uuidString
          && ($0["rawPath"] as? String) == "/images/missing.png"
      })
    XCTAssertFalse(
      brokenRefs.contains {
        ($0["draftID"] as? String) == mediaAudit.secretDraftID.uuidString
          || ($0["rawPath"] as? String) == "/images/secret-missing.png"
      })
  }
}

private func stubJSONHTTPResponse(
  request: URLRequest, payload: [String: Any]
) throws -> (Data, URLResponse) {
  let data = try JSONSerialization.data(withJSONObject: payload)
  let url = request.url ?? URL(fileURLWithPath: "/")
  guard
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
  else { throw URLError(.badServerResponse) }
  return (data, response)
}

private actor StubStreamingAIChatTransport: AIChatStreamingTransport {
  private let chunks: [String]
  init(chunks: [String]) { self.chunks = chunks }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    try stubJSONHTTPResponse(
      request: request,
      payload: [
        "model": "stub-model",
        "choices": [
          ["message": ["role": "assistant", "content": chunks.joined()], "finish_reason": "stop"]
        ],
      ])
  }

  func lines(for request: URLRequest) async throws -> (
    AsyncThrowingStream<String, Error>, URLResponse
  ) {
    let url = request.url ?? URL(fileURLWithPath: "/")
    guard
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else { throw URLError(.badServerResponse) }
    let streamChunks = chunks
    let stream = AsyncThrowingStream<String, Error> { continuation in
      do {
        for (index, chunk) in streamChunks.enumerated() {
          var choice: [String: Any] = ["delta": ["content": chunk]]
          if index == streamChunks.count - 1 { choice["finish_reason"] = "stop" }
          let jsonData = try JSONSerialization.data(withJSONObject: ["choices": [choice]])
          if let jsonText = String(data: jsonData, encoding: .utf8) {
            continuation.yield("data: \(jsonText)")
            continuation.yield("")
          }
        }
        continuation.yield("data: [DONE]")
        continuation.yield("")
        continuation.finish()
      } catch {
        continuation.finish(throwing: error)
      }
    }
    return (stream, response)
  }
}

private actor StubNonStreamingAIChatTransport: AIChatTransport {
  private let reply: String
  init(reply: String) { self.reply = reply }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    try stubJSONHTTPResponse(
      request: request,
      payload: [
        "model": "stub-model",
        "choices": [
          ["message": ["role": "assistant", "content": reply], "finish_reason": "stop"]
        ],
      ])
  }
}

extension BrowserWorkbenchParityWave2Tests {
  func testGalleryKeepsPrivateImageHiddenAfterItsDraftIsRecycled() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let images = root.appendingPathComponent("static/images")
    try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
    for name in ["public.png", "private.png"] {
      try Data([1, 2, 3]).write(to: images.appendingPathComponent(name))
    }
    let media = try TestWorkbenchFixture.makeMediaAudit(
      repositoryRoot: root,
      visibleBody: "![public](/images/public.png)", privateBody: "![private](/images/private.png)")
    let store = media.fixture.store
    let session = store.makeBrowserWorkbenchSession()
    func listedNames() async throws -> [String] {
      let result = try await session.handle(path: "/api/media/list", payload: [:])
      return try XCTUnwrap(result["images"] as? [[String: Any]]).compactMap {
        $0["name"] as? String
      }
    }
    let before = try await listedNames()
    XCTAssertEqual(before, ["public.png"])
    store.deleteDraft(id: media.secretDraftID)
    XCTAssertTrue(store.recycledDrafts.contains { $0.draft.id == media.secretDraftID })
    let after = try await listedNames()
    XCTAssertEqual(after, ["public.png"])
  }
}
