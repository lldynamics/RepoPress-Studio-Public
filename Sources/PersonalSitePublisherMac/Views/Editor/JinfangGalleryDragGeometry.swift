import SwiftUI

/// All frames and pointer locations use the scroll viewport's named coordinate
/// space. Reordering is committed on release so moving a tile cannot cancel its
/// own gesture or make a stationary pointer repeatedly swap the same two items.
enum JinfangGalleryDragTarget: Equatable {
  case image(UUID)
  case end
}

struct JinfangGalleryDragGeometry: Equatable {
  var tiles: [UUID: CGRect] = [:]
  var endZone: CGRect?

  func target(at location: CGPoint, dragging id: UUID) -> JinfangGalleryDragTarget? {
    if let endZone, endZone.contains(location) { return .end }
    guard let target = tiles.first(where: { $0.value.contains(location) })?.key,
      target != id
    else { return nil }
    return .image(target)
  }
}

struct JinfangGalleryDragGeometryPreference: PreferenceKey {
  static var defaultValue: JinfangGalleryDragGeometry { .init() }

  static func reduce(
    value: inout JinfangGalleryDragGeometry, nextValue: () -> JinfangGalleryDragGeometry
  ) {
    let next = nextValue()
    value.tiles.merge(next.tiles) { _, replacement in replacement }
    if let endZone = next.endZone { value.endZone = endZone }
  }
}
