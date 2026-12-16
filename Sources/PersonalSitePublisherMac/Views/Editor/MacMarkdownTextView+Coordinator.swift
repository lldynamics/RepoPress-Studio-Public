import AppKit
import OSLog
import PublishingDomainContracts
import PublishingKnowledgeCore
import PublishingMarkdownCore
import SwiftUI

extension MacMarkdownTextView {
  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    @Binding var text: String
    @Binding var selectedRange: NSRange
    @Binding var isFrontMatterSelection: Bool
    var currentDocumentID: UUID?
    var bodyMarkdown: String {
      didSet { cachedSourceLineIndex = nil }
    }
    var bodyUTF16Offset: Int
    var isFrontMatterFolded = false
    var requiresFrontMatterEnvelope: Bool
    var hasValidDocumentBodyMapping: Bool
    var allowsLiveBodyChanges: Bool
    var isAwaitingDocumentValidation = false
    private var cachedSourceLineIndex: MarkdownSourceLineIndex?
    var sourceLineIndex: MarkdownSourceLineIndex {
      if let cachedSourceLineIndex { return cachedSourceLineIndex }
      let index = MarkdownSourceLineIndex(bodyMarkdown)
      cachedSourceLineIndex = index
      return index
    }

    // Reading the UTF-8 view in bulk avoids the per-scalar conversion of
    // makeContiguousUTF8() on TextKit-backed strings. Keep native values shared.
    static func nativeEditorSnapshot(_ text: String) -> String {
      text.isContiguousUTF8 ? text : String(decoding: text.utf8, as: UTF8.self)
    }

    func acceptBodyEdit(_ body: String, replacing documentRange: NSRange, isComposing: Bool) {
      // Share one native snapshot with the live buffer and its observers.
      // Returning to the original text would otherwise make each equality
      // check walk the entire bridged TextKit string scalar by scalar.
      let body = isComposing ? body : Self.nativeEditorSnapshot(body)
      let range = NSRange(
        location: documentRange.location - bodyUTF16Offset,
        length: documentRange.length
      )
      // Never build the index just for typing. Marked text can have multiple
      // should-change callbacks for a single replacement, so rebuild lazily.
      let index = isComposing ? nil : cachedSourceLineIndex?.applying(range, in: body)
      bodyMarkdown = body
      cachedSourceLineIndex = index
    }

    var representedText: String
    var documentEnvelope: MarkdownDocumentEnvelope
    var onStatisticsChanged: ((MarkdownEditorStatistics) -> Void)?
    var onPasteMessage: ((String) -> Void)?
    var onGhostTextAccepted: ((String) -> Void)?
    var onGhostTextDismissed: (() -> Void)?
    var onSSGSnippetShortcut: ((MarkdownCompletionCandidate) -> Void)?
    let contextualAnchorPublication: MarkdownContextualAnchorPublication
    var onDroppedFiles: (([URL]) -> Void)?
    var onDroppedMarkdown: ((String, NSRange, KnowledgeCitation?) -> Void)?
    var onLiveBodyChange: ((String, String) -> Void)?
    weak var textView: NSTextView?
    weak var commandTarget: MarkdownEditorCommandTarget?
    let syntaxHighlightDebouncer = MarkdownSyntaxHighlightDebouncer()
    let syntaxTreeSynchronizationDebouncer = MarkdownSyntaxHighlightDebouncer()
    var syntaxAttributeApplicationTask: Task<Void, Never>?
    var syntaxAttributeApplicationGeneration: UInt64 = 0
    var inlineAttachmentDrawingApplicationTask: Task<Void, Never>?
    var inlineAttachmentDrawingApplicationGeneration: UInt64 = 0
    var syntaxParsedSnapshotCache: MarkdownSyntaxHighlightSnapshot?
    // A lexical preview advances the displayed revision, but accumulated edits
    // still refer to the snapshot that was synchronized with the syntax tree.
    var syntaxPreviewBase: MarkdownSyntaxHighlightSnapshot?
    var syntaxParsedRunIndex: MarkdownSyntaxHighlightRunIndex?
    var syntaxPaintedDocumentRevision: UInt64?
    var paintedSyntaxViewportRange: NSRange?
    var paintedSyntaxSelectionRange: NSRange?
    var collapsedSyntaxMarkerRanges: [NSRange] = []
    var foldedBodyHeadingLocations: Set<Int> = []
    var activeFoldedSections: [MarkdownFoldableSection] = []
    var activeFoldedDocumentRanges: [NSRange] = []
    var onAutoUnfoldBodyHeadingLocations: ((Set<Int>) -> Void)? = { _ in }
    var pendingSyntaxHighlightPlan: MarkdownSyntaxHighlightPlan?
    var syntaxCodeBlockRanges: [NSRange]?
    var syntaxDocumentRevision: UInt64 = 0
    var syntaxParsedDocumentRevision: UInt64?
    var syntaxTreeDocumentRevision: UInt64?
    var pendingSyntaxParserEdit: MarkdownSyntaxHighlightEditAccumulator?
    let syntaxHighlightParser = MarkdownSyntaxHighlightParser()
    let syntaxHighlightSignposter = OSSignposter(
      subsystem: "com.jinfang.PersonalSitePublisherMac",
      category: "MarkdownSyntax"
    )
    let syntaxHighlightLogger = Logger(
      subsystem: "com.jinfang.PersonalSitePublisherMac",
      category: "MarkdownSyntax"
    )
    var hasLoggedSyntaxTelemetryActivation = false
    var loggedSyntaxFallbackCount = 0
    let statisticsSession: MarkdownEditorStatisticsSession
    var pendingTextEdit: MarkdownTextEdit?
    var pendingTextEditRequiresInference = false
    var isApplyingRepresentedText = false
    // The native view owns provisional IME text. Keep one stable base through
    // replacements so the final candidate can be staged as a single edit.
    var compositionBaseBody: String?
    var lastCommittedText: String
    var lastCommittedSelectedRange: NSRange
    var lastCommittedIsFrontMatterSelection: Bool
    var pendingTextBindingValue: String?
    var onDocumentTextCommitted: ((String, String) -> Void)?
    var onTerminationSessionFlush: (() -> Void)?
    var pendingSelectedRangeBindingValue: NSRange?
    var pendingFrontMatterBindingValue: Bool?
    var bindingFlushTask: Task<Void, Never>?
    var lastAppliedEditRequestID: UUID?
    var pendingFocusRequest: MarkdownTextFocusRequest?
    var lastAppliedFocusRequestID: UUID?
    var focusRequestTask: Task<Void, Never>?
    var ghostText = ""
    var isWritingToolsSessionActive = false
    var inlineAIReviewPresentation: MarkdownEditorInlineAIReviewPresentation?
    var ssgSnippets: [MarkdownSnippet]
    weak var ghostTextOverlayView: MarkdownGhostTextOverlayView?
    var comfortConfiguration: MarkdownEditorComfortConfiguration
    var syntaxHighlightPalette: MarkdownTextViewSyntaxPalette
    var diagnostics: [MarkdownInlineDiagnostic]
    var attachments: [DraftAttachment]
    var readOnlyNativePresentationEnabled: Bool
    var readOnlyPresentationDocument: MarkdownTextKit2PresentationDocument?
    var readOnlyPresentationSourceSelection: NSRange?
    var readOnlyPresentationEditableAttributedSnapshot: NSAttributedString?
    var readOnlyPresentationCachedOutput: MarkdownTextKit2ReadOnlyPresentationFactory.Output?
    var readOnlyPresentationCachedBodyMarkdown: String?
    var readOnlyPresentationCachedBodyUTF16Offset: Int?
    var readOnlyPresentationCachedAttachments: [DraftAttachment] = []
    var readOnlyPresentationCachedAvailableWidth: CGFloat?
    var readOnlyPresentationCachedBaseFontSize: CGFloat?
    var readOnlyPresentationTask: Task<Void, Never>?
    var readOnlyPresentationImageTasks: [Task<Void, Never>] = []
    var inlineAttachmentDrawingDescriptors: [String: MarkdownInlineAttachmentDrawing] = [:]
    var inlineAttachmentGeometryReservations:
      [String: MarkdownInlineAttachmentGeometryReservation] = [:]
    var inlineAttachmentImageTasks: [String: Task<Void, Never>] = [:]
    var inlineAttachmentPaintedRanges: [NSRange] = []
    let inlineAttachmentImagePreparation = MarkdownInlineImagePreparationSession()
    var inlineAttachmentPlan: MarkdownInlineAttachmentPlan?
    let liveBlockPreviews = MarkdownLiveBlockPreviewSession()
    var inlineAttachmentPlanDocumentRevision: UInt64?
    var inlineAttachmentPlanBodyUTF16Offset: Int?
    var inlineAttachmentPlanComputationCount = 0
    var inlineAttachmentPlanIncrementalUpdateCount = 0
    var inlineAttachmentReferenceLookupCache: [String: DraftAttachment]?
    var appliedParagraphHighlightRange: NSRange?
    var appliedParagraphHighlightGeometryRange: NSRange?
    var appliedDiagnosticOverlays: [MarkdownEditorDiagnosticOverlay] = []
    var cachedDocumentDiagnosticOverlays: [MarkdownEditorDiagnosticOverlay] = []
    var cachedDiagnosticOverlayRevision: UInt64?
    var cachedDiagnosticOverlayBodyUTF16Offset: Int?
    var cachedDiagnosticOverlayDocumentLength: Int?
    let scrollSyncBridge: MarkdownScrollViewSyncBridge
    let smartEditingService = MarkdownSmartEditingService()
    let smartPasteService = MarkdownSmartPasteService()
    let richTextPasteService = MarkdownRichTextPasteService()
    let formattingService = MarkdownFormattingService()
    let advancedEditingService = MarkdownAdvancedEditingService()
    let tableEditingService = MarkdownTableEditingService()
    let delimitedTablePasteService = MarkdownDelimitedTablePasteService()
    let pastedImageFileStore: PastedImageFileStore
    // Publish on trailing idle edges: a 120 ms cadence races the next edit. The old
    // 180 ms statistics delivery could start a second window-wide layout.
    // The live body channel above still stages every accepted edit immediately.
    let bindingFlushClock: any Clock<Duration>
    var isApplyingAutomaticPairing = false
    var isApplyingCollaborativeEdits = false

    init(
      text: Binding<String>,
      documentID: UUID? = nil,
      bodyMarkdown: String,
      bodyUTF16Offset: Int,
      bindingFlushClock: any Clock<Duration> = ContinuousClock(),
      statisticsClock: any Clock<Duration> = ContinuousClock(),
      pastedImageFileStore: PastedImageFileStore =
        CandidateWorkspaceIsolation
        .makePastedImageStore(),
      allowsLiveBodyChanges: Bool = true,
      selectedRange: Binding<NSRange>,
      isFrontMatterSelection: Binding<Bool>,
      comfortConfiguration: MarkdownEditorComfortConfiguration,
      diagnostics: [MarkdownInlineDiagnostic],
      attachments: [DraftAttachment] = [],
      readOnlyNativePresentationEnabled: Bool = false,
      ghostText: String,
      inlineAIReviewPresentation: MarkdownEditorInlineAIReviewPresentation? = nil,
      ssgSnippets: [MarkdownSnippet],
      onStatisticsChanged: @escaping (MarkdownEditorStatistics) -> Void,
      onPasteMessage: @escaping (String) -> Void,
      onGhostTextAccepted: @escaping (String) -> Void,
      onGhostTextDismissed: @escaping () -> Void,
      onSSGSnippetShortcut: @escaping (MarkdownCompletionCandidate) -> Void,
      onLiveBodyChange: @escaping (String, String) -> Void = { _, _ in },
      onDocumentTextCommitted: @escaping (String, String) -> Void = { _, _ in },
      onTerminationSessionFlush: @escaping () -> Void = {},
      onContextualAnchorChanged: @escaping (MarkdownContextualPopoverAnchor?) -> Void = { _ in },
      onScrollPositionChanged: @escaping (MarkdownScrollSyncPosition) -> Void,
      onDroppedFiles: @escaping ([URL]) -> Void,
      onDroppedMarkdown: @escaping (String, NSRange, KnowledgeCitation?) -> Void
    ) {
      _text = text
      self.currentDocumentID = documentID
      self.bodyMarkdown = bodyMarkdown
      self.bodyUTF16Offset = bodyUTF16Offset
      self.bindingFlushClock = bindingFlushClock
      self.pastedImageFileStore = pastedImageFileStore
      statisticsSession = MarkdownEditorStatisticsSession(clock: statisticsClock)
      var envelope = MarkdownDocumentEnvelope()
      let hasDelimitedFrontMatter = envelope.bodyUTF16Offset(in: text.wrappedValue) != nil
      documentEnvelope = envelope
      requiresFrontMatterEnvelope = bodyUTF16Offset > 0 || hasDelimitedFrontMatter
      hasValidDocumentBodyMapping = !requiresFrontMatterEnvelope || hasDelimitedFrontMatter
      self.allowsLiveBodyChanges = allowsLiveBodyChanges
      representedText = text.wrappedValue
      _selectedRange = selectedRange
      _isFrontMatterSelection = isFrontMatterSelection
      lastCommittedText = text.wrappedValue
      lastCommittedSelectedRange = selectedRange.wrappedValue
      lastCommittedIsFrontMatterSelection = isFrontMatterSelection.wrappedValue
      self.onLiveBodyChange = onLiveBodyChange
      self.onDocumentTextCommitted = onDocumentTextCommitted
      self.onTerminationSessionFlush = onTerminationSessionFlush
      self.comfortConfiguration = comfortConfiguration
      syntaxHighlightPalette = MarkdownTextViewSyntaxPalette(
        configuration: comfortConfiguration
      )
      self.diagnostics = diagnostics
      self.attachments = attachments
      self.readOnlyNativePresentationEnabled = readOnlyNativePresentationEnabled
      self.onStatisticsChanged = onStatisticsChanged
      self.onPasteMessage = onPasteMessage
      self.onGhostTextAccepted = onGhostTextAccepted
      self.onGhostTextDismissed = onGhostTextDismissed
      self.onSSGSnippetShortcut = onSSGSnippetShortcut
      contextualAnchorPublication = MarkdownContextualAnchorPublication(
        onChange: onContextualAnchorChanged
      )
      self.onDroppedFiles = onDroppedFiles
      self.onDroppedMarkdown = onDroppedMarkdown
      self.ghostText = ghostText
      self.inlineAIReviewPresentation = inlineAIReviewPresentation
      self.ssgSnippets = ssgSnippets
      scrollSyncBridge = MarkdownScrollViewSyncBridge(
        source: .editor,
        onPositionChanged: onScrollPositionChanged
      )
      super.init()
      statisticsSession.currentContext = { [weak self] in self?.statisticsDocumentContext }
      statisticsSession.onStatisticsChanged = { [weak self] in self?.deliverStatistics($0) }
      MacMarkdownEditorTerminationFlushRegistry.register(self)
    }

    convenience init(
      text: Binding<String>,
      bodyMarkdown: String,
      bodyUTF16Offset: Int,
      bindingFlushClock: any Clock<Duration> = ContinuousClock(),
      statisticsClock: any Clock<Duration> = ContinuousClock(),
      selectedRange: Binding<NSRange>,
      isFrontMatterSelection: Binding<Bool>,
      comfortConfiguration: MarkdownEditorComfortConfiguration,
      diagnostics: [MarkdownInlineDiagnostic],
      onStatisticsChanged: @escaping (MarkdownEditorStatistics) -> Void,
      onPasteMessage: @escaping (String) -> Void,
      onLiveBodyChange: @escaping (String, String) -> Void = { _, _ in },
      onScrollPositionChanged: @escaping (MarkdownScrollSyncPosition) -> Void,
      onDroppedFiles: @escaping ([URL]) -> Void
    ) {
      self.init(
        text: text,
        bodyMarkdown: bodyMarkdown,
        bodyUTF16Offset: bodyUTF16Offset,
        bindingFlushClock: bindingFlushClock,
        statisticsClock: statisticsClock,
        selectedRange: selectedRange,
        isFrontMatterSelection: isFrontMatterSelection,
        comfortConfiguration: comfortConfiguration,
        diagnostics: diagnostics,
        ghostText: "",
        ssgSnippets: [],
        onStatisticsChanged: onStatisticsChanged,
        onPasteMessage: onPasteMessage,
        onGhostTextAccepted: { _ in },
        onGhostTextDismissed: {},
        onSSGSnippetShortcut: { _ in },
        onLiveBodyChange: onLiveBodyChange,
        onDocumentTextCommitted: { _, _ in },
        onContextualAnchorChanged: { _ in },
        onScrollPositionChanged: onScrollPositionChanged,
        onDroppedFiles: onDroppedFiles,
        onDroppedMarkdown: { _, _, _ in }
      )
    }

    func clearCallbacksForDismantle() {
      onStatisticsChanged = nil
      onPasteMessage = nil
      onGhostTextAccepted = nil
      onGhostTextDismissed = nil
      onSSGSnippetShortcut = nil
      onDroppedFiles = nil
      onDroppedMarkdown = nil
      onLiveBodyChange = nil
      onAutoUnfoldBodyHeadingLocations = nil
      onDocumentTextCommitted = nil
      onTerminationSessionFlush = nil
      statisticsSession.currentContext = nil
      statisticsSession.onStatisticsChanged = nil
    }

    deinit {
      syntaxAttributeApplicationTask?.cancel()
      inlineAttachmentDrawingApplicationTask?.cancel()
      for task in inlineAttachmentImageTasks.values {
        task.cancel()
      }
      readOnlyPresentationTask?.cancel()
      for task in readOnlyPresentationImageTasks {
        task.cancel()
      }
      focusRequestTask?.cancel()
      bindingFlushTask?.cancel()
    }
  }
}
