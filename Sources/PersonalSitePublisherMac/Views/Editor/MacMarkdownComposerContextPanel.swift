import SwiftUI

extension MacMarkdownComposerView {
  var availableWritingContextPanels: [MarkdownWritingContextPanel] {
    var panels: [MarkdownWritingContextPanel] = []
    if hasSelectedText || canShowSelectionActions {
      panels.append(.selectionTools)
    }
    if selectionEditPreview != nil {
      panels.append(.aiReview)
    }
    if activeInsertedImageMetadataBinding != nil {
      panels.append(.imageInfo)
    }
    panels.append(.outline)
    return panels
  }

  func showWritingContextPanel(_ panel: MarkdownWritingContextPanel) {
    guard availableWritingContextPanels.contains(panel) else { return }
    activeWritingContextPanel = panel
    if panel == .outline {
      scheduleMarkdownAnalysis(immediate: true, includeOutline: true)
    }
  }

  func dismissWritingContextPanel() {
    activeWritingContextPanel = nil
  }

  func dismissOutlinePanel() {
    activeWritingContextPanel = nil
    isOutlinePinned = false
  }

  func toggleOutlinePinned() {
    isOutlinePinned.toggle()
    activeWritingContextPanel = .outline
    // Pinning changes the presentation boundary. Always refresh from the
    // current draft so a diagnostics-only or older generation cannot supply
    // the outline shown in the newly pinned panel.
    scheduleMarkdownAnalysis(immediate: true, includeOutline: true)
  }

  var activeOutlineItemID: String? {
    MarkdownOutlinePresentationPolicy.activeItemID(
      in: outlineItems,
      selectedRange: selectedRange
    )
  }

  @ViewBuilder
  func outlinePanelContent(
    width: CGFloat = 280, dockSide: MarkdownOutlineDockSide = .right,
    onSetDockSide: ((MarkdownOutlineDockSide) -> Void)? = nil
  ) -> some View {
    MarkdownOutlinePopover(
      items: outlineItems,
      activeItemID: activeOutlineItemID,
      collapsedItemIDs: $editorSessionState.collapsedOutlineItemIDs,
      foldedBodyHeadingLocations: foldedBodyHeadingLocations,
      canFoldBody: canFoldOutlineBody,
      canPromoteSubtree: canPromoteOutlineSubtree,
      canDemoteSubtree: canDemoteOutlineSubtree,
      isPinned: isOutlinePinned,
      width: width,
      fillsAvailableHeight: true,
      dockSide: dockSide,
      onSetDockSide: onSetDockSide,
      documentID: draft.id,
      bodyRevision: editorBodyRevision,
      isSnapshotCurrent: isOutlineSnapshotCurrent,
      canUseAI: isAIEnabledForDraft && !isSelectionAIActionRunning && frontMatterIssue == nil,
      onSelect: { item in
        selectOutlineItem(item)
        if !isOutlinePinned {
          dismissWritingContextPanel()
        }
      },
      onAction: performOutlineAction,
      onMove: reorderOutlineSection,
      onTogglePinned: toggleOutlinePinned,
      onClose: dismissOutlinePanel
    )
  }

  @ViewBuilder
  func writingContextPanelContent(for panel: MarkdownWritingContextPanel) -> some View {
    switch panel {
    case .selectionTools:
      if canShowSelectionActions {
        SelectionActionBar(
          isSelectionAIActionRunning: isSelectionAIActionRunning,
          activeSelectionActionName: activeSelectionAIAction?.localizedDisplayName,
          hasLatestAssistantMessage: latestAssistantMessageForCurrentDraft != nil,
          hasPendingCitationBacklinkRetry:
            selectionActionState.pendingCitationBacklinkRetry?.draftID == draft.id,
          selectionActionMessage: selectionActionMessage,
          onSelectSelectionAction: performSelectionAIAction,
          onSelectConvergedSelectionAction: performConvergedSelectionAIAction,
          onApplyLatestAIReply: applyLatestAIReplyToSelection,
          onRetryCitationBacklink: retryPendingKnowledgeCitationBacklinks,
          onInsertImages: {
            let requestedDraftID = draft.id
            Task {
              let urls = await ImageSelectionPanel.chooseImages()
              guard draft.id == requestedDraftID, !urls.isEmpty else { return }
              insertImageReferences(urls)
            }
          },
          onCheckSelectedPublicRisk: checkSelectedPublicRisk,
          onOpenAITemplateLibrary: {
            isAITemplateLibraryPresented = true
          },
          availabilityForSelectionAction: { kind in
            selectionAIActionAvailability(kind)
          }
        )
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        writingContextPanelEmptyState(
          title: "没有活动选区",
          message: "先在正文中选择文字，再打开选区工具。",
          systemImage: "text.cursor"
        )
      }

    case .aiReview:
      if let selectionEditPreview {
        SelectionEditPreviewPanel(
          preview: selectionEditPreview,
          isRefining: isSelectionAIActionRunning,
          refiningMessage: selectionActionMessage,
          onApply: applySelectionEditPreview,
          onRefine: refineSelectionEditPreview,
          onDiscard: discardSelectionEditPreview
        )
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        writingContextPanelEmptyState(
          title: "没有待审阅的 AI 建议",
          message: "AI 生成的改写会先出现在这里，确认后才会写入正文。",
          systemImage: "sparkles.rectangle.stack"
        )
      }

    case .imageInfo:
      if let metadata = activeInsertedImageMetadataBinding,
        let activeIndex = activeInsertedImageMetadataIndex
      {
        InsertedImageMetadataPanel(
          metadata: metadata,
          position: activeIndex + 1,
          total: insertedImageMetadataDrafts.count,
          canMovePrevious: activeIndex > 0,
          canMoveNext: activeIndex + 1 < insertedImageMetadataDrafts.count,
          onSetCover: { isCover in
            setPendingImageCover(isCover, attachmentID: metadata.wrappedValue.id)
          },
          onMovePrevious: moveToPreviousInsertedImage,
          onApplyAndAdvance: applyInsertedImageMetadataAndAdvance,
          onOpenInspector: openInsertedImageInspector,
          onDismiss: dismissInsertedImageMetadata
        )
        .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        writingContextPanelEmptyState(
          title: "没有待完善的图片",
          message: "插入图片后，可以在这里补充 Alt、Caption 和封面状态。",
          systemImage: "photo"
        )
      }

    case .outline:
      outlinePanelContent()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func writingContextPanelEmptyState(
    title: LocalizedStringKey,
    message: LocalizedStringKey,
    systemImage: String
  ) -> some View {
    VStack(spacing: 8) {
      Image(systemName: systemImage)
        .font(.workbenchTitle2)
        .foregroundStyle(.workbenchSecondary)
      Text(title)
        .font(.workbenchBody.weight(.medium))
      Text(message)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, minHeight: 150)
    .padding(WorkbenchSpacing.content)
  }
}
