import SwiftUI

struct WorkspaceFocusModeCommandAction {
  let isActive: Bool
  let canToggle: Bool
  let toggle: () -> Void
}

/// The scene owns focus. Separate document windows fall back to a local binding.
private enum WorkspaceFocusBindingKey: EnvironmentKey {
  static let defaultValue: Binding<Bool>? = nil
}

extension EnvironmentValues {
  var workspaceWritingFocus: Binding<Bool>? {
    get { self[WorkspaceFocusBindingKey.self] }
    set { self[WorkspaceFocusBindingKey.self] = newValue }
  }
}

struct WorkspaceWritingFocusButton: View {
  @Binding var isActive: Bool
  let compact: Bool

  var body: some View {
    let title = isActive ? String(localized: "退出专注") : String(localized: "专注")
    Button {
      isActive.toggle()
    } label: {
      Label(title, systemImage: isActive ? "arrow.down.right.and.arrow.up.left" : "viewfinder")
    }
    .buttonStyle(WorkspaceToolbarIconButtonStyle(isActive: isActive, showsTitle: !compact))
    .help(title + " (⇧⌘F)")
    .accessibilityLabel(title)
    .accessibilityIdentifier("workspace-writing-focus")
  }
}
