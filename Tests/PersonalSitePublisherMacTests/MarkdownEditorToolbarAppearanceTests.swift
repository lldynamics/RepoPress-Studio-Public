import AppKit
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class MarkdownEditorToolbarAppearanceTests: XCTestCase {
  func testSurfaceStatesOnInheritedWritingSurface() throws {
    for scheme in [ColorScheme.light, .dark] {
      for warmPaper in [false, true] {
        let normal = try render(scheme: scheme, warmPaper: warmPaper)
        let hover = try render(scheme: scheme, warmPaper: warmPaper, hovered: true)
        let pressed = try render(scheme: scheme, warmPaper: warmPaper, pressed: true)
        let selected = try render(scheme: scheme, warmPaper: warmPaper, selected: true)
        let focused = try render(scheme: scheme, warmPaper: warmPaper, focused: true)
        let disabled = try render(scheme: scheme, warmPaper: warmPaper, disabled: true)

        // Inside the control but outside its synthetic glyph, normal inherits the surrounding surface.
        XCTAssertLessThan(distance(normal, 25, 25, normal, 5, 5), 0.02)
        XCTAssertGreaterThan(difference(normal, hover), 0.0001)
        XCTAssertGreaterThan(difference(hover, pressed), 0.0001)
        XCTAssertGreaterThan(difference(normal, selected), 0.0001)
        XCTAssertGreaterThan(difference(normal, focused), 0.0001)
        // The disabled glyph moves closer to the background, rather than disappearing.
        let enabledContrast = distance(normal, 35, 25, normal, 5, 5)
        let disabledContrast = distance(disabled, 35, 25, disabled, 5, 5)
        XCTAssertGreaterThan(disabledContrast, 0.01)
        XCTAssertLessThan(disabledContrast, enabledContrast)
      }
    }
  }

  private func render(
    scheme: ColorScheme, warmPaper: Bool, hovered: Bool = false,
    pressed: Bool = false, selected: Bool = false, focused: Bool = false, disabled: Bool = false
  ) throws -> NSBitmapImageRep {
    let host = NSHostingView(
      rootView:
        Rectangle().fill(Color.primary).frame(width: 8, height: 8)
        .frame(width: 30, height: 30)
        .modifier(
          MarkdownEditorToolbarChrome(
            isHovered: hovered, isPressed: pressed,
            isSelected: selected, isFocused: focused)
        )
        .disabled(disabled)
        .frame(width: 70, height: 50)
        .background(WorkbenchWritingSurface.color(usesWarmPaper: warmPaper))
        .environment(\.colorScheme, scheme))
    host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    host.frame = NSRect(x: 0, y: 0, width: 70, height: 50)
    host.layoutSubtreeIfNeeded()
    XCTAssertNil(host.window)
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    return bitmap
  }

  private func distance(
    _ a: NSBitmapImageRep, _ ax: Int, _ ay: Int,
    _ b: NSBitmapImageRep, _ bx: Int, _ by: Int
  ) -> CGFloat {
    guard let x = a.colorAt(x: ax, y: ay)?.usingColorSpace(.deviceRGB),
      let y = b.colorAt(x: bx, y: by)?.usingColorSpace(.deviceRGB)
    else { return 0 }
    return abs(x.redComponent - y.redComponent) + abs(x.greenComponent - y.greenComponent)
      + abs(x.blueComponent - y.blueComponent)
  }

  private func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> CGFloat {
    var total: CGFloat = 0
    for y in 0..<min(a.pixelsHigh, b.pixelsHigh) {
      for x in 0..<min(a.pixelsWide, b.pixelsWide) {
        total += distance(a, x, y, b, x, y)
      }
    }
    return total / CGFloat(a.pixelsWide * a.pixelsHigh)
  }
}
