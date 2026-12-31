import AppKit
import SwiftUI

/// Resize from the width actually shown. A saved preference can be outside the
/// range of a smaller window and must survive a cancelled or blocked drag.
struct WorkbenchPaneResize {
  let initial: CGFloat
  let trailing: Bool
  let constrain: (CGFloat) -> CGFloat

  init(preferred: CGFloat, trailing: Bool, constrain: @escaping (CGFloat) -> CGFloat) {
    self.initial = constrain(preferred)
    self.trailing = trailing
    self.constrain = constrain
  }

  static func split(
    contentWidth: CGFloat, fraction: Double, trailing: Bool,
    paneWidth: (CGFloat, Double) -> CGFloat
  ) -> Self {
    // Resolve policy bounds once in points. Converting each pointer delta
    // through a fraction introduces rounding drift at the pane edge.
    let minimum = paneWidth(contentWidth, 0)
    let maximum = paneWidth(contentWidth, 1)
    return Self(preferred: paneWidth(contentWidth, fraction), trailing: trailing) { width in
      min(maximum, max(minimum, width))
    }
  }

  func width(translation: CGFloat) -> CGFloat {
    guard translation.isFinite, translation != 0 else { return initial }
    return constrain(initial + (trailing ? -translation : translation))
  }

  func commit(translation: CGFloat, update: (CGFloat) -> Void) {
    let result = width(translation: translation)
    guard result != initial else { return }
    update(result)
  }
}

/// The owning layout reads the transient translation. Publish to shared
/// preferences or the window's tab model only once, when the drag completes.
struct WorkbenchPaneDivider: View {
  @Environment(\.workbenchAccentColor) private var accent
  @State private var hovered = false
  @FocusState private var focused: Bool
  let resize: WorkbenchPaneResize
  let translation: GestureState<CGFloat>
  let step: CGFloat
  var handleWidth: CGFloat = WorkbenchSpacing.control
  let onCommit: (CGFloat) -> Void

  var body: some View {
    let active = hovered || focused || translation.wrappedValue != 0
    ZStack {
      Rectangle()
        .fill(active ? accent : Color(nsColor: .separatorColor))
        .frame(width: active ? 2 : 1)
      Capsule()
        .fill(active ? accent : WorkbenchTheme.secondaryText.opacity(0.55))
        .frame(width: 3, height: 28)
      ResizeCursorArea()
    }
    .frame(width: handleWidth)
    .frame(maxHeight: .infinity)
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
    .gesture(
      DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .updating(translation) { value, delta, _ in
          delta = value.translation.width
        }
        .onEnded { value in
          resize.commit(translation: value.translation.width, update: onCommit)
        }
    )
    .focusable()
    .focused($focused)
    .onMoveCommand { direction in
      switch direction {
      case .left: resize.commit(translation: -step, update: onCommit)
      case .right: resize.commit(translation: step, update: onCommit)
      default: break
      }
    }
    .accessibilityElement()
    .accessibilityHint("使用左右方向键调整宽度")
    .accessibilityAdjustableAction { direction in
      let increase = resize.trailing ? -step : step
      switch direction {
      case .increment: resize.commit(translation: increase, update: onCommit)
      case .decrement: resize.commit(translation: -increase, update: onCommit)
      @unknown default: break
      }
    }
  }
}

private struct ResizeCursorArea: NSViewRepresentable {
  func makeNSView(context: Context) -> CursorRectView { CursorRectView() }
  func updateNSView(_ view: CursorRectView, context: Context) {}

  final class CursorRectView: NSView {
    // The first drag in another window should resize it, even before it is key.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
      addCursorRect(bounds, cursor: .resizeLeftRight)
    }
  }
}
