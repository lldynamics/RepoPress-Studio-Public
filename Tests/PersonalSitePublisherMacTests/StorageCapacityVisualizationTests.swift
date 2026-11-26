import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class StorageCapacityVisualizationTests: XCTestCase {
  func testEmptyAndMultipleCategoriesRemainAccessibleAndLaidOut() throws {
    for values: (Int64, Int64, Int64, Int64, Int64, Int64) in [
      (0, 0, 0, 0, 0, 0),
      (100, 30, 25, 20, 15, 10),
    ] {
      let ui = EditorAccessibilityFixture(
        StorageCapacityVisualization(
          totalByteCount: values.0, knowledgeLibraryByteCount: values.1,
          rssReaderByteCount: values.2, managedAttachmentsByteCount: values.3,
          automaticBackupsByteCount: values.4, otherByteCount: values.5
        ), width: 500, height: 100)
      defer { ui.tearDown() }

      let bar = try XCTUnwrap(ui.element(label: "存储空间占用比例图"))
      let frame = try XCTUnwrap(bar.object.accessibilityFrame?())
      XCTAssertGreaterThan(frame.width, 0)
      XCTAssertGreaterThan(frame.height, 0)
      for label in ["资料库", "RSS", "附件", "备份", "其他"] {
        let legend = try XCTUnwrap(
          ui.elements().first { $0.accessibilityValue() as? String == label },
          "Missing legend: \(label)")
        let legendFrame = try XCTUnwrap(legend.object.accessibilityFrame?())
        XCTAssertGreaterThan(legendFrame.width, 0, label)
        XCTAssertGreaterThan(legendFrame.height, 0, label)
      }
    }
  }
}
