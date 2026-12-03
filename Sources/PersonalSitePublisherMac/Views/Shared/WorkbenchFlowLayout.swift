import SwiftUI

/// Left-aligned wrapping layout for chips and tags. Wrapping keeps every
/// option visible in narrow panes instead of hiding them behind a horizontal
/// scroller.
struct WorkbenchFlowLayout: Layout {
  var horizontalSpacing: CGFloat = WorkbenchSpacing.icon
  var verticalSpacing: CGFloat = WorkbenchSpacing.icon

  init(
    horizontalSpacing: CGFloat = WorkbenchSpacing.icon,
    verticalSpacing: CGFloat = WorkbenchSpacing.icon
  ) {
    self.horizontalSpacing = horizontalSpacing
    self.verticalSpacing = verticalSpacing
  }

  init(spacing: CGFloat, lineSpacing: CGFloat? = nil) {
    self.horizontalSpacing = spacing
    self.verticalSpacing = lineSpacing ?? spacing
  }

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGSize {
    let rows = rows(for: subviews, maxWidth: proposal.width ?? .infinity)
    let width = rows.map(\.width).max() ?? 0
    let gaps = verticalSpacing * CGFloat(max(rows.count - 1, 0))
    let height = rows.map(\.height).reduce(0, +) + gaps
    return CGSize(width: proposal.width ?? width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    var y = bounds.minY
    for row in rows(for: subviews, maxWidth: bounds.width) {
      var x = bounds.minX
      for index in row.indices {
        let size = subviews[index].sizeThatFits(.unspecified)
        subviews[index].place(
          at: CGPoint(x: x, y: y),
          proposal: ProposedViewSize(size)
        )
        x += size.width + horizontalSpacing
      }
      y += row.height + verticalSpacing
    }
  }

  private struct Row {
    var indices: [Int] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
  }

  private func rows(for subviews: Subviews, maxWidth: CGFloat) -> [Row] {
    var rows: [Row] = []
    var current = Row()
    for index in subviews.indices {
      let size = subviews[index].sizeThatFits(.unspecified)
      let proposedWidth =
        current.indices.isEmpty ? size.width : current.width + horizontalSpacing + size.width
      if !current.indices.isEmpty, proposedWidth > maxWidth {
        rows.append(current)
        current = Row()
      }
      current.width =
        current.indices.isEmpty ? size.width : current.width + horizontalSpacing + size.width
      current.height = max(current.height, size.height)
      current.indices.append(index)
    }
    if !current.indices.isEmpty { rows.append(current) }
    return rows
  }
}
