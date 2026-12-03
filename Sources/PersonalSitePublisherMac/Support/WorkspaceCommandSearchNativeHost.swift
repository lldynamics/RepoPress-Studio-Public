import AppKit
import SwiftUI

/// The composed search button needs a custom-view toolbar item. An explicit
/// AppKit host prevents the native toolbar's button extraction from dropping
/// its HStack label, and gives the toolbar a stable fitting size at insertion.
struct WorkspaceCommandSearchNativeHost: NSViewRepresentable {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let density: WorkspaceTopBarPresentation.Density
  let action: () -> Void

  private var fittingSize: NSSize {
    let scale = WorkbenchTextScale.current
    return NSSize(
      width: WorkspaceTopBarPresentation.searchWidth(for: density, scale: scale),
      height: WorkspaceTopBarPresentation.searchHeight(scale: scale)
    )
  }

  private var content: WorkspaceCommandSearchHostedContent {
    WorkspaceCommandSearchHostedContent(
      density: density,
      size: fittingSize,
      accentColor: workbenchAccentColor,
      action: action
    )
  }

  func makeNSView(context: Context) -> NSHostingView<WorkspaceCommandSearchHostedContent> {
    let host = NSHostingView(rootView: content)
    host.sizingOptions = [.intrinsicContentSize]
    host.setFrameSize(fittingSize)
    return host
  }

  func updateNSView(_ host: NSHostingView<WorkspaceCommandSearchHostedContent>, context: Context) {
    host.rootView = content
    host.setFrameSize(fittingSize)
    host.invalidateIntrinsicContentSize()
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    nsView: NSHostingView<WorkspaceCommandSearchHostedContent>,
    context: Context
  ) -> CGSize? {
    fittingSize
  }
}

struct WorkspaceCommandSearchHostedContent: View {
  let density: WorkspaceTopBarPresentation.Density
  let size: NSSize
  let accentColor: Color
  let action: () -> Void

  var body: some View {
    OmniCommandSearchBar(density: density, action: action)
      .environment(\.workbenchAccentColor, accentColor)
      .workbenchTypography()
      .frame(width: size.width, height: size.height)
  }
}
