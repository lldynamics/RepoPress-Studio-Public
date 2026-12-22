import Foundation
import RepoPressAppleSupport
import XCTest

final class IntakeFileTests: XCTestCase {
  func testExclusivePrivateFileRejectsOversizeAndLinkedReads() throws {
    let manager = FileManager.default
    let dir = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: dir) }
    let file = dir.appendingPathComponent("synthetic")
    let bytes = Data([1, 2, 3])
    try IntakeFile.write(bytes, to: file)
    let attrs = try manager.attributesOfItem(atPath: file.path)
    XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
    XCTAssertEqual(try IntakeFile.read(file, limit: 3), bytes)
    XCTAssertThrowsError(try IntakeFile.write(bytes, to: file))
    XCTAssertThrowsError(try IntakeFile.read(file, limit: 2))
    let alias = dir.appendingPathComponent("alias")
    try manager.createSymbolicLink(at: alias, withDestinationURL: file)
    XCTAssertThrowsError(try IntakeFile.read(alias, limit: 3))
    try manager.linkItem(at: file, to: dir.appendingPathComponent("duplicate"))
    XCTAssertThrowsError(try IntakeFile.read(file, limit: 3))
  }
}
