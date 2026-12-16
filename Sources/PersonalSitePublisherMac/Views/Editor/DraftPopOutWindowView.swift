import PublishingWorkbenchCore
import SwiftUI

/// An editor-only scene backed by the same revisioned draft buffers as the
/// workspace. Navigation and command routing remain local to this window.
struct DraftPopOutWindowView: View {
  let store: WorkbenchStore
  let draftID: UUID
  private let draftList: DraftListStore
  @Environment(\.dismiss) private var dismiss
  @Environment(\.controlActiveState) private var controlActiveState
  @StateObject private var windowSession: WorkspaceWindowSession
  @StateObject private var sceneCommandRouter = WorkspaceSceneCommandRouter()

  init(store: WorkbenchStore, draftID: UUID) {
    self.store = store
    self.draftID = draftID
    draftList = store.draftList
    _windowSession = StateObject(
      wrappedValue: WorkspaceWindowSession(selectedSection: .writing, selectedDraftID: draftID)
    )
  }

  var body: some View {
    let _ = draftList.presentationRevision
    Group {
      if let draft = store.draft(for: draftID) {
        MacMarkdownComposerView(
          draft: Binding(
            get: { store.draft(for: draftID) ?? draft },
            set: { store.updateDraftMetadataFromEditor($0) }
          ),
          store: store
        )
        .id(draftID)
        .navigationTitle(store.privateContentDisplay(for: draft).title)
      } else {
        VStack(spacing: WorkbenchSpacing.control) {
          EmptyStateView(
            title: "草稿已不可用",
            message: "这篇草稿已从工作区移除。",
            systemImage: "doc.questionmark"
          )
          Button("关闭窗口") {
            dismiss()
          }
          .buttonStyle(.bordered)
          .accessibilityIdentifier("draft-pop-out-close-unavailable")
        }
        .padding(.bottom, WorkbenchSpacing.spacious)
        .navigationTitle("独立草稿")
      }
    }
    .frame(minWidth: 620, minHeight: 440)
    .environment(\.workspaceWindowID, windowSession.windowID)
    .environment(\.workspaceWindowSession, windowSession)
    .environment(\.workspaceWindowIsKey, windowSession.isKeyWindow)
    .environmentObject(sceneCommandRouter)
    .focusedSceneObject(sceneCommandRouter)
    .onAppear(perform: synchronizeWindowActivity)
    .onChange(of: controlActiveState) { _, _ in
      synchronizeWindowActivity()
    }
    .onDisappear {
      windowSession.setKeyWindow(false) { _, _ in }
      sceneCommandRouter.clearAll()
    }
  }

  private func synchronizeWindowActivity() {
    windowSession.setKeyWindow(controlActiveState == .key) { section, selectedDraftID in
      if store.selectedSection != section {
        store.selectSection(section)
      }
      _ = store.activateDraftSelectionContext(selectedDraftID)
    }
  }
}
