import Foundation
import XCTest

@testable import PersonalSitePublisherMac

final class WorkbenchShortcutRequestExtendedTests: XCTestCase {
  func testParsesExtendedRepopressRoutesAndRejectsUnsafeInputs() throws {
    XCTAssertEqual(
      WorkbenchShortcutRequest(
        url: try makeURL("repopress://quick-note?title=Idea&text=Hello%20World&private=true")),
      .quickNote(text: "Hello World", title: "Idea", isPrivate: true)
    )
    XCTAssertEqual(
      WorkbenchShortcutRequest(url: try makeURL("repopress://quick-note?body=OnlyBody")),
      .quickNote(text: "OnlyBody", title: nil, isPrivate: false)
    )
    XCTAssertEqual(
      WorkbenchShortcutRequest(url: try makeURL("repopress://search?q=Swift%206")),
      .search(query: "Swift 6")
    )
    let noteID = UUID()
    XCTAssertEqual(
      WorkbenchShortcutRequest(url: try makeURL("repopress://open-note?id=\(noteID.uuidString)")),
      .openNote(noteID)
    )
    XCTAssertEqual(
      WorkbenchShortcutRequest(
        url: try makeURL("repopress://save-web?url=https%3A%2F%2Fexample.com%2Fpost&title=Clip")),
      .saveWeb(url: try makeURL("https://example.com/post"), title: "Clip")
    )
    XCTAssertEqual(
      WorkbenchShortcutRequest(url: try makeURL("repopress://open-section?section=content-health")),
      .openSection("content-health")
    )

    for rejected in [
      "repopress://quick-note",
      "repopress://quick-note?private=maybe&text=hi",
      "repopress://quick-note?text=a&body=b",
      "repopress://search?q=",
      "repopress://search?q=ok&extra=1",
      "repopress://open-note?id=not-a-uuid",
      "repopress://save-web?url=http%3A%2F%2Finsecure.example.com",
      "repopress://save-web?url=https%3A%2F%2Fuser:pass%40example.com%2Fsecret",
      "repopress://open-section?section=settings-delete",
    ] {
      XCTAssertNil(WorkbenchShortcutRequest(url: try makeURL(rejected)), rejected)
    }

    XCTAssertEqual(
      WorkbenchSectionShortcutResolver.section(for: "rss", rssEnabled: true), .rss)
    XCTAssertNil(WorkbenchSectionShortcutResolver.section(for: "rss", rssEnabled: false))
    XCTAssertEqual(
      WorkbenchSectionShortcutResolver.section(for: "content-health", rssEnabled: true),
      .contentHealth)
  }

  func testMCPModeParsesAndServesJSONRPCStdioSession() throws {
    let parsed = try WorkbenchHeadlessCommandLine.parse([
      "--mcp", "--data-root", "/tmp/mcp-root", "--allow-writes",
    ])
    XCTAssertEqual(parsed.mode, .mcp)
    XCTAssertTrue(parsed.writes)
    XCTAssertThrowsError(
      try WorkbenchHeadlessCommandLine.parse(["--headless", "--mcp", "--data-root", "/tmp/a"]))

    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "MCPCLI-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: root)
      } catch {}
    }

    let inputURL = root.appendingPathComponent("stdin")
    let outputURL = root.appendingPathComponent("stdout")
    let diagnosticsURL = root.appendingPathComponent("stderr")
    let session =
      [
        #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#,
        #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
        #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
      ].joined(separator: "\n") + "\n"
    try Data(session.utf8).write(to: inputURL)
    try Data().write(to: outputURL)
    try Data().write(to: diagnosticsURL)

    let input = try FileHandle(forReadingFrom: inputURL)
    let output = try FileHandle(forWritingTo: outputURL)
    let diagnostics = try FileHandle(forWritingTo: diagnosticsURL)
    defer {
      do { try input.close() } catch {}
      do { try output.close() } catch {}
      do { try diagnostics.close() } catch {}
    }

    let status = WorkbenchHeadlessCommandLine.run(
      arguments: ["--mcp", "--data-root", root.appendingPathComponent("unused").path],
      input: input, output: output, diagnostics: diagnostics
    )
    XCTAssertEqual(status, 0)
    let outText = try String(contentsOf: outputURL, encoding: .utf8)
    let lines = outText.split(separator: "\n")
    // Notification emits no response, so 3 inputs -> 2 JSON-RPC responses.
    XCTAssertEqual(lines.count, 2)
    let first = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
    XCTAssertEqual(first["id"] as? Int, 1)
    let second = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: Any])
    XCTAssertEqual(second["id"] as? Int, 2)
    let tools = try XCTUnwrap(
      (second["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    XCTAssertTrue(tools.contains { $0["name"] as? String == "repopress_workspace_describe" })
  }

  private func makeURL(_ raw: String) throws -> URL {
    try XCTUnwrap(URL(string: raw))
  }
}
