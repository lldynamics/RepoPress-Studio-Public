import SwiftUI

/// The visible text column, including TextKit's line-fragment padding.
/// Native geometry wins once the editor has measured its actual viewport,
/// including a legacy scroller or a deferred live-resize container width.
struct MarkdownEditorColumnGeometry: Equatable {
  static let horizontalInset: CGFloat = 16
  static let lineFragmentPadding: CGFloat = 5

  let paneWidth: CGFloat
  let leading: CGFloat
  let width: CGFloat

  static func containerWidth(viewportWidth: CGFloat, preferredBodyWidth: CGFloat) -> CGFloat {
    min(preferredBodyWidth, max(viewportWidth - horizontalInset * 2, 1))
  }

  static func fitting(paneWidth: CGFloat, preferredBodyWidth: CGFloat) -> Self {
    let container = containerWidth(
      viewportWidth: paneWidth, preferredBodyWidth: preferredBodyWidth)
    return Self(
      paneWidth: paneWidth,
      leading: max(horizontalInset, ((paneWidth - container) / 2).rounded(.down))
        + lineFragmentPadding,
      width: max(container - lineFragmentPadding * 2, 1)
    )
  }
}

/// Measures and places one header group against the same column as the editor.
/// Unlike a GeometryReader, this preserves the child's intrinsic height.
struct MarkdownEditorColumnLayout: Layout {
  var preferredBodyWidth: CGFloat
  var geometry: MarkdownEditorColumnGeometry? = nil

  private func column(for paneWidth: CGFloat) -> MarkdownEditorColumnGeometry {
    if let geometry, abs(geometry.paneWidth - paneWidth) < 0.5 {
      return geometry
    }
    return .fitting(paneWidth: paneWidth, preferredBodyWidth: preferredBodyWidth)
  }

  func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGSize {
    let proposedWidth = proposal.width ?? geometry?.paneWidth
    let paneWidth =
      proposedWidth.flatMap { $0.isFinite ? max($0, 1) : nil }
      ?? preferredBodyWidth + MarkdownEditorColumnGeometry.horizontalInset * 2
    let column = column(for: paneWidth)
    let height =
      subviews.first?.sizeThatFits(
        ProposedViewSize(width: column.width, height: proposal.height)
      ).height ?? 0
    return CGSize(width: paneWidth, height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let column = column(for: bounds.width)
    subviews.first?.place(
      at: CGPoint(x: bounds.minX + column.leading, y: bounds.minY), anchor: .topLeading,
      proposal: ProposedViewSize(width: column.width, height: bounds.height)
    )
  }
}
