import Foundation
import XCTest

@testable import PersonalSitePublisherMac

final class WorkbenchHeadlessCommandLineTests: XCTestCase {
  func testOptionsRequireExplicitAbsoluteRootAndRejectAmbiguousFlags() throws {
    let parsed = try WorkbenchHeadlessCommandLine.parse([
      "--headless", "--data-root", "/tmp/example data", "--allow-writes",
    ])
    XCTAssertEqual(parsed.root?.path, "/tmp/example data")
    XCTAssertTrue(parsed.writes)
    for arguments in [
      ["--headless"], ["--headless", "--data-root", "relative"],
      ["--headless", "--data-root"], ["--headless", "--unknown"],
      ["--headless", "--data-root", "/tmp/a", "--data-root", "/tmp/b"],
      ["--headless", "--allow-writes", "--allow-writes", "--data-root", "/tmp/a"],
      ["--data-root", "/tmp/a"],
    ] {
      XCTAssertThrowsError(try WorkbenchHeadlessCommandLine.parse(arguments), "\(arguments)")
    }
  }

  func testJSONLinesContinuesAfterMalformedInputAndHandlesFinalLineWithoutNewline() throws {
    let request = #"{"version":1,"id":"valid","command":"capabilities"}"#
    let result = try run("broken JSON\n" + request)
    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.diagnostics.isEmpty)
    let lines = result.output.split(separator: "\n")
    XCTAssertEqual(lines.count, 2)
    let first = try envelope(String(lines[0]))
    let second = try envelope(String(lines[1]))
    XCTAssertEqual(first["ok"] as? Bool, false)
    XCTAssertEqual(second["ok"] as? Bool, true)
    XCTAssertEqual(second["id"] as? String, "valid")
    XCTAssertFalse(
      try XCTUnwrap(second["result"] as? [String: Any])["writesEnabled"] as? Bool ?? true)
  }

  func testOversizedLineIsDrainedAndNextRequestStillWorks() throws {
    let oversized = String(repeating: "x", count: 2 * 1_024 * 1_024 + 1)
    let request = #"{"version":1,"id":"next","command":"capabilities"}"#
    let result = try run(oversized + "\n" + request + "\n")
    XCTAssertEqual(result.status, 1)
    let lines = result.output.split(separator: "\n")
    XCTAssertEqual(lines.count, 2)
    let error = try XCTUnwrap(envelope(String(lines[0]))["error"] as? [String: Any])
    XCTAssertEqual(error["code"] as? String, "request_too_large")
    XCTAssertEqual(try envelope(String(lines[1]))["id"] as? String, "next")
  }

  func testHelpAndUsageNeverWriteNonJSONToStdout() throws {
    for arguments in [["--headless", "--help"], ["--headless", "--data-root"]] {
      let result = try run("", arguments: arguments)
      XCTAssertTrue(result.output.isEmpty)
      XCTAssertTrue(result.diagnostics.contains("Usage:"))
      XCTAssertEqual(result.status, arguments.contains("--help") ? 0 : 2)
    }
  }

  func testCRLFAndEmptyInput() throws {
    let empty = try run("")
    XCTAssertEqual(empty.status, 0)
    XCTAssertTrue(empty.output.isEmpty)
    let request = #"{"version":1,"id":"crlf","command":"capabilities"}"#
    let result = try run(request + "\r\n")
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(try envelope(result.output)["id"] as? String, "crlf")
  }

  private func envelope(_ text: String) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  }

  private func run(_ text: String, arguments: [String]? = nil) throws
    -> (status: Int32, output: String, diagnostics: String)
  {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "HeadlessCLI-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let inputURL = root.appendingPathComponent("stdin")
    let outputURL = root.appendingPathComponent("stdout")
    let diagnosticsURL = root.appendingPathComponent("stderr")
    try Data(text.utf8).write(to: inputURL)
    try Data().write(to: outputURL)
    try Data().write(to: diagnosticsURL)
    let input = try FileHandle(forReadingFrom: inputURL)
    let output = try FileHandle(forWritingTo: outputURL)
    let diagnostics = try FileHandle(forWritingTo: diagnosticsURL)
    defer {
      try? input.close()
      try? output.close()
      try? diagnostics.close()
    }
    let status = WorkbenchHeadlessCommandLine.run(
      arguments: arguments ?? [
        "--headless", "--data-root", root.appendingPathComponent("unused").path,
      ],
      input: input, output: output, diagnostics: diagnostics)
    return (
      status, try String(contentsOf: outputURL, encoding: .utf8),
      try String(contentsOf: diagnosticsURL, encoding: .utf8)
    )
  }
}
