import AppKit
import PublishingWorkbenchCore
import SwiftUI

extension MacMarkdownComposerView {
  func toggleLiveEditing() {
    let controller = editorSessionState.liveEditingController
    if controller.isEnabled {
      controller.pause()
      return
    }
    prepareLiveEditingController()
    controller.isSetupPresented = true
  }

  func showLiveEditingHistory() {
    let controller = editorSessionState.liveEditingController
    if !controller.isConfigured(for: editorSessionState.commandTarget, documentID: draft.id) {
      prepareLiveEditingController()
    }
    controller.beginHistoryObservation()
    controller.isHistoryPresented = true
  }

  private func prepareLiveEditingController() {
    let controller = editorSessionState.liveEditingController
    let documentID = draft.id
    let target = editorSessionState.commandTarget
    let profile = store.profile(for: draft)
    let config = store.aiProviderConfig(for: profile)
    let editingStore = store
    let editingActions = aiActions
    let readiness = {
      guard let liveDraft = editingStore.draft(for: documentID),
        editingStore.aiProviderConfig(for: editingStore.profile(for: liveDraft)) == config,
        !config.isRetiredAccountConnection,
        !liveDraft.isPrivate || config.isLocalEndpoint,
        editingActions.dataSharingConsent(for: config).isGranted
      else { return false }
      let hasKey =
        profile.aiConnectionProfileID.map {
          editingActions.keyAvailability(forConnectionProfileID: $0).hasToken
        } ?? editingActions.tokenAvailability.hasToken
      return !config.normalizedModel.isEmpty && (!config.requiresAPIKey || hasKey)
    }
    func editorSnapshot(allowsFrontMatterSelection: Bool = false) -> AILiveEditingSnapshot? {
      let buffer = editingStore.draftBodyEditorBuffer(for: documentID)
      guard
        let snapshot = target.liveEditingSnapshot(
          documentID: documentID, revision: buffer.revision,
          allowsFrontMatterSelection: allowsFrontMatterSelection),
        snapshot.text.utf16.elementsEqual(buffer.bodyMarkdown.utf16)
      else { return nil }
      return snapshot
    }
    controller.configure(
      target: target,
      providerSummary: config.normalizedDisplayName + " · " + config.normalizedModel,
      writerName: profile.defaultAuthor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? String(localized: "作者") : profile.defaultAuthor,
      readiness: readiness,
      snapshot: { editorSnapshot() },
      systemSnapshot: { editorSnapshot(allowsFrontMatterSelection: true) },
      request: { ticket in
        try await editingActions.requestLiveEditing(
          snapshot: ticket.snapshot, operationID: ticket.id)
      },
      apply: { application, proposals, expected in
        let buffer = editingStore.draftBodyEditorBuffer(for: documentID)
        guard buffer.revision == expected.revision,
          buffer.bodyMarkdown.utf16.elementsEqual(expected.text.utf16)
        else { return false }
        return target.applyLiveEditing(application, proposals: proposals, expected: expected)
      },
      cancel: { operationID in
        editingActions.cancelLiveEditing(documentID: documentID, operationID: operationID)
      })
  }
}

extension MacMarkdownEditorToolbar {
  @ViewBuilder
  func liveEditingHistoryButton(showsTitle: Bool) -> some View {
    if let show = actions.onShowLiveEditingHistory {
      Button(action: show) {
        editorActionLabel("编辑历史", systemName: "clock.arrow.circlepath", showsTitle: showsTitle)
      }
      .buttonStyle(MarkdownEditorToolbarButtonStyle(showsTitle: showsTitle))
      .help("按作者查看本次会话的编辑并安全撤销")
      .accessibilityLabel("本次会话的编辑历史")
      .accessibilityIdentifier("markdown-live-editing-history")
    }
  }

  @ViewBuilder
  func liveEditingButton(showsTitle: Bool) -> some View {
    if let toggle = actions.onToggleLiveEditing {
      Button(action: toggle) {
        editorActionLabel("共同编辑", systemName: "person.2", showsTitle: showsTitle)
      }
      .buttonStyle(
        MarkdownEditorToolbarButtonStyle(
          showsTitle: showsTitle, isSelected: liveEditingController.isEnabled)
      )
      .help(
        liveEditingController.statusText.isEmpty
          ? String(localized: "开启或暂停 AI 自动共同编辑") : liveEditingController.statusText
      )
      .accessibilityLabel("AI 共同编辑")
      .accessibilityValue(
        liveEditingController.isEnabled ? String(localized: "已开启") : String(localized: "已暂停")
      )
      .accessibilityIdentifier("markdown-live-editing-toggle")
    }
  }
}
