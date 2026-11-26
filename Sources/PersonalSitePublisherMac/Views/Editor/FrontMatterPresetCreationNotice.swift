import AppKit
import PublishingWorkbenchCore
import SwiftUI

extension MacMarkdownComposerView {
  @ViewBuilder
  var editorNotices: some View {
    FrontMatterPresetCreationNotice(store: store, draftID: draft.id)
    duplicateBodyTitleNotice
  }
}

/// Observes only the preset warning publisher for this single draft so
/// unrelated `WorkbenchStore` updates never re-render editor notices.
struct FrontMatterPresetCreationNotice: View {
  let store: WorkbenchStore
  let draftID: UUID
  @State private var message: String?
  @Environment(\.openSettings) private var openSettings
  @Environment(\.settingsWorkspaceCommandAction) private var settingsWorkspaceCommandAction

  init(store: WorkbenchStore, draftID: UUID) {
    self.store = store
    self.draftID = draftID
    _message = State(initialValue: store.newArticleFrontMatterPresetWarnings[draftID])
  }

  var body: some View {
    Group {
      if let message {
        HStack(alignment: .top, spacing: 8) {
          VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
            Label(message, systemImage: "exclamationmark.triangle")
              .font(.workbenchMetadata)
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityLabel(message)
            Button("打开新文章默认设置") {
              SettingsNavigation.present(
                destination: .articleDefaults,
                workspaceAction: settingsWorkspaceCommandAction
              ) { openSettings() }
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("new-article-front-matter-preset-open-settings")
          }
          Spacer(minLength: 0)
          Button {
            store.dismissNewArticleFrontMatterPresetWarning(for: draftID)
          } label: {
            Image(systemName: "xmark")
          }
          .buttonStyle(.borderless)
          .accessibilityLabel("关闭预设提示")
        }
        .padding(WorkbenchSpacing.content)
        .background(WorkbenchTheme.warning.opacity(WorkbenchOpacity.noticeBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("new-article-front-matter-preset-warning")
        .onAppear { announce(message) }
        .onChange(of: message) { _, updated in announce(updated) }
      }
    }
    .onReceive(
      store.$newArticleFrontMatterPresetWarnings
        .map { $0[draftID] }
        .removeDuplicates()
    ) { updated in
      message = updated
    }
  }

  private func announce(_ message: String) {
    guard let application = NSApp else { return }
    NSAccessibility.post(
      element: application,
      notification: .announcementRequested,
      userInfo: [
        .announcement: message,
        .priority: NSAccessibilityPriorityLevel.medium.rawValue,
      ])
  }
}
