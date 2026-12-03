import Foundation
import PublishingMarkdownCore
import SwiftUI

extension MacMarkdownComposerView {
  static let splitPreviewDefaultEnabledKey = "workspace.markdownSplitPreviewEnabled"

  var splitPreviewTheme: MarkdownSplitPreviewTheme {
    MarkdownSplitPreviewTheme(
      isDark: colorScheme == .dark,
      isHighContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
      usesWarmPaper: isWarmPaperBackgroundEnabled,
      fontSize: editorFontSize,
      lineSpacing: editorLineSpacing,
      usesSerifBody: MarkdownEditorBodyFontStyle.resolved(rawValue: editorBodyFontStyleRawValue)
        == .serif
    )
  }

  func toggleSplitPreview() {
    isSplitPreviewPresented.toggle()
    editorSessionState.isSplitPreviewPresentedFlag = isSplitPreviewPresented
    if isActiveEditorPane {
      UserDefaults.standard.set(isSplitPreviewPresented, forKey: Self.splitPreviewDefaultEnabledKey)
    }
    if isSplitPreviewPresented, isSplitPreviewScrollSyncEnabled {
      editorSessionState.splitPreviewController.applyEditorScroll(
        MarkdownScrollSyncUpdate(
          source: .editor,
          progress: editorScrollProgress,
          sourceLine: nil
        )
      )
    }
  }

  func configureSplitPreviewCallbacks() {
    editorSessionState.isSplitPreviewPresentedFlag = isSplitPreviewPresented
    editorSessionState.isSplitPreviewScrollSyncEnabledFlag = isSplitPreviewScrollSyncEnabled
    editorSessionState.jumpToMarkdownLineHandler = { line in
      onActivateEditorPane?()
      jumpToMarkdownLine(line)
    }
    editorSessionState.splitPreviewController.onPreviewScroll = { [weak editorSessionState] pos in
      guard let session = editorSessionState,
        session.isSplitPreviewPresentedFlag,
        session.isSplitPreviewScrollSyncEnabledFlag
      else { return }
      let update = MarkdownScrollSyncUpdate(
        source: .preview,
        progress: pos.progress,
        sourceLine: pos.sourceLine
      )
      session.commandTarget.applySynchronizedScroll(update)
    }
    editorSessionState.splitPreviewController.onJumpToSourceLine = {
      [weak editorSessionState] line in
      editorSessionState?.jumpToMarkdownLineHandler?(line)
    }
  }

  // Full-bleed writing surface: the pane itself is the page, so the editor is
  // not inset as a bordered card inside it.
  private var editorSurface: some View {
    MarkdownSplitPreviewDockSurface(isPresented: isSplitPreviewPresented) {
      markdownEditor
        .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
    } preview: {
      MarkdownSplitPreviewPane(
        controller: editorSessionState.splitPreviewController,
        draftID: draft.id,
        title: draft.title,
        bodyMarkdown: editorBody,
        theme: splitPreviewTheme,
        attachments: draft.attachments,
        isScrollSyncEnabled: Binding(
          get: { isSplitPreviewScrollSyncEnabled },
          set: { newValue in
            isSplitPreviewScrollSyncEnabled = newValue
            editorSessionState.isSplitPreviewScrollSyncEnabledFlag = newValue
          }
        ),
        onClose: {
          if isSplitPreviewPresented {
            toggleSplitPreview()
          }
        }
      )
    }
  }

  var editorOverlaySurface: some View {
    ZStack(alignment: .top) {
      MarkdownOutlineDockSurface(
        isPresented: activeWritingContextPanel == .outline,
        onClose: dismissOutlinePanel
      ) {
        editorSurface
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } outline: { width, side, setSide in
        outlinePanelContent(width: width, dockSide: side, onSetDockSide: setSide)
      }

      writingContextPanelOverlay
      if !isOutlinePinned && activeWritingContextPanel == nil && !outlineItems.isEmpty {
        HStack {
          Spacer()
          MarkdownOutlineMinimap(
            items: outlineItems, activeItemID: activeOutlineItemID,
            documentLength: (editorBody as NSString).length,
            isSnapshotCurrent: isOutlineSnapshotCurrent,
            onSelect: selectOutlineItem, onReveal: showOutline
          )
        }
        .padding(.trailing, WorkbenchSpacing.card)
        .padding(.vertical, WorkbenchSpacing.content)
      }
      automaticImageImportToastOverlay
    }
  }

  @ViewBuilder
  private var automaticImageImportToastOverlay: some View {
    VStack {
      if let toast = automaticImageImportToast {
        Spacer(minLength: 0)
        Label(toast.message, systemImage: "photo.badge.checkmark")
          .font(.workbenchBody.weight(.medium))
          .padding(.horizontal, WorkbenchSpacing.content)
          .padding(.vertical, WorkbenchSpacing.control)
          .workbenchGlassSurface(material: .regularMaterial, in: Capsule())
          .shadow(color: .black.opacity(0.16), radius: 8, x: 0, y: 3)
          .accessibilityIdentifier("markdown-automatic-image-import-toast")
          .transition(
            WorkbenchMotion.statusTransition(reduceMotion: accessibilityReduceMotion)
          )
      }
    }
    .padding(.bottom, WorkbenchSpacing.content)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .allowsHitTesting(false)
    .zIndex(5)
    .animation(
      WorkbenchMotion.animation(
        for: .statusChange,
        reduceMotion: accessibilityReduceMotion
      ),
      value: automaticImageImportToast?.id
    )
  }

  @ViewBuilder
  private var writingContextPanelOverlay: some View {
    if let panel = activeWritingContextPanel, panel != .outline {
      HStack {
        Spacer(minLength: 0)
        MarkdownWritingContextPanelContainer(
          selectedPanel: panel,
          onClose: dismissWritingContextPanel
        ) {
          writingContextPanelContent(for: panel)
        }
      }
      .padding(WorkbenchSpacing.card)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
      .zIndex(4)
    }
  }
}
