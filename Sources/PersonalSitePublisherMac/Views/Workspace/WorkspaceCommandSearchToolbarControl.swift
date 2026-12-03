import SwiftUI

@MainActor
struct WorkspaceCommandSearchToolbarControl: View {
  let density: WorkspaceTopBarPresentation.Density
  let action: () -> Void

  var body: some View {
    let scale = WorkbenchTextScale.current
    WorkspaceCommandSearchNativeHost(
      density: density,
      action: action
    )
    .frame(
      width: WorkspaceTopBarPresentation.searchWidth(for: density, scale: scale),
      height: WorkspaceTopBarPresentation.searchHeight(scale: scale)
    )
  }
}
