import Foundation
import XCTest

@testable import PersonalSitePublisherMac

final class JinfangGalleryDragGeometryTests: XCTestCase {
  func testThumbnailAndBlankCardAreaUseTheSameDropTarget() {
    let first = UUID()
    let second = UUID()
    let dragged = UUID()
    let geometry = JinfangGalleryDragGeometry(
      tiles: [
        first: CGRect(x: 4, y: 4, width: 250, height: 270),
        second: CGRect(x: 270, y: 4, width: 250, height: 270),
        dragged: CGRect(x: 536, y: 4, width: 250, height: 270),
      ], endZone: CGRect(x: 0, y: 290, width: 800, height: 32))
    XCTAssertEqual(geometry.target(at: CGPoint(x: 100, y: 80), dragging: dragged), .image(first))
    XCTAssertEqual(geometry.target(at: CGPoint(x: 100, y: 245), dragging: dragged), .image(first))
    XCTAssertNil(geometry.target(at: CGPoint(x: 600, y: 80), dragging: dragged))
    XCTAssertNil(geometry.target(at: CGPoint(x: 260, y: 80), dragging: dragged))
    XCTAssertEqual(geometry.target(at: CGPoint(x: 400, y: 305), dragging: dragged), .end)
    XCTAssertNil(geometry.target(at: CGPoint(x: 400, y: 360), dragging: dragged))
  }

  func testHitTestingUsesScrolledViewportFrames() {
    let target = UUID()
    let geometry = JinfangGalleryDragGeometry(
      tiles: [target: CGRect(x: 4, y: -100, width: 250, height: 270)])
    XCTAssertEqual(geometry.target(at: CGPoint(x: 100, y: 20), dragging: UUID()), .image(target))
    XCTAssertNil(geometry.target(at: CGPoint(x: 100, y: 220), dragging: UUID()))
  }

  func testPreferenceReductionRetainsEveryTileAndTheEndZone() {
    let first = UUID()
    let second = UUID()
    var value = JinfangGalleryDragGeometry(tiles: [first: .zero])
    JinfangGalleryDragGeometryPreference.reduce(value: &value) {
      .init(tiles: [second: CGRect(x: 1, y: 2, width: 3, height: 4)])
    }
    JinfangGalleryDragGeometryPreference.reduce(value: &value) {
      .init(endZone: CGRect(x: 5, y: 6, width: 7, height: 8))
    }
    XCTAssertEqual(Set(value.tiles.keys), [first, second])
    XCTAssertEqual(value.endZone, CGRect(x: 5, y: 6, width: 7, height: 8))
  }
}
