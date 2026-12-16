import SwiftUI

extension MacMarkdownComposerView {
  var focusBinding: Binding<Bool> { windowFocus ?? $independentFocus }
  var isFocusModeActive: Bool { focusBinding.wrappedValue }

  func syncFocusToolbarVisibility() {
    zenModeController.setZenModeActive(isFocusModeActive)
  }

  var integratedFormattingToolbar: MacMarkdownFormattingToolbar {
    MacMarkdownFormattingToolbar(
      onApplyMarkdownFormatting: applyMarkdownFormatting,
      onApplyAdvancedFormatting: applyMenuAdvancedMarkdownFormatting,
      onInsertCodeBlock: insertCodeBlock,
      onInsertTable: insertTable,
      onInsertHorizontalRule: insertHorizontalRule,
      onInsertInternalLink: {
        guard requireBodyEditingContext() else { return }
        isInternalLinkPickerPresented = true
      },
      onShowSnippets: {
        guard requireBodyEditingContext() else { return }
        isSnippetLibraryPresented = true
      },
      onInsertImage: {
        guard requireBodyEditingContext() else { return }
        let requestedDraftID = draft.id
        Task {
          let urls = await ImageSelectionPanel.chooseImages()
          guard draft.id == requestedDraftID, !urls.isEmpty else { return }
          insertImageReferences(urls)
        }
      },
      onInsertVideo: {
        guard requireBodyEditingContext() else { return }
        let requestedDraftID = draft.id
        Task {
          let urls = await VideoSelectionPanel.chooseVideos()
          guard draft.id == requestedDraftID, !urls.isEmpty else { return }
          insertVideoReferences(urls)
        }
      },
      onFormatChineseTypography: applyMenuChineseTypography,
      presentation: .integrated
    )
  }
}
