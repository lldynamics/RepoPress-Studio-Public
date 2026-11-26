import Foundation
import PublishingCoreSupport

public enum AIPublishingSelectionEditApplication: String, Codable, Hashable, Sendable {
  case replaceRange
  case insertAfterRange
  case insertAtRange

  public var displayName: String {
    switch self {
    case .replaceRange:
      return "替换选区"
    case .insertAfterRange:
      return "插入到选区后"
    case .insertAtRange:
      return "插入到当前位置"
    }
  }
}

public enum AIPublishingSelectionQuickRefinement: Hashable, Sendable {
  case regenerate
  case shorter
  case moreConversational
  case custom(String)

  public var displayName: String {
    switch self {
    case .regenerate:
      return CoreL10n.text("重新生成")
    case .shorter:
      return CoreL10n.text("缩短一点")
    case .moreConversational:
      return CoreL10n.text("更口语化")
    case .custom:
      return CoreL10n.text("微调改写")
    }
  }
}

public struct AIPublishingSelectionEditPreview: Identifiable, Hashable, Sendable {
  public var id: UUID
  public var draftID: ArticleDraft.ID
  public var sourceBodyMarkdown: String
  public var kind: AIPublishingActionKind
  public var convergence: AIPublishingActionConvergence?
  public var range: NSRange
  public var originalText: String
  public var replacementText: String
  public var application: AIPublishingSelectionEditApplication
  public var providerName: String
  public var model: String
  public var knowledgeCitations: [KnowledgeCitation]
  public var isTruncated: Bool

  public init(
    id: UUID = UUID(),
    draftID: ArticleDraft.ID,
    sourceBodyMarkdown: String,
    kind: AIPublishingActionKind,
    convergence: AIPublishingActionConvergence? = nil,
    range: NSRange,
    originalText: String,
    replacementText: String,
    application: AIPublishingSelectionEditApplication = .replaceRange,
    providerName: String = "",
    model: String = "",
    knowledgeCitations: [KnowledgeCitation] = [],
    isTruncated: Bool = false
  ) {
    self.id = id
    self.draftID = draftID
    self.sourceBodyMarkdown = sourceBodyMarkdown
    self.kind = kind
    self.convergence = convergence
    self.range = range
    self.originalText = originalText
    self.replacementText = replacementText
    self.application = application
    self.providerName = providerName
    self.model = model
    self.knowledgeCitations = knowledgeCitations
    self.isTruncated = isTruncated
  }

  public var canRefineSelection: Bool {
    destination == .bodyEdit
      && application == .replaceRange
      && !originalText.trimmedForPublishing.isEmpty
  }

  public func refinementConvergence(
    for refinement: AIPublishingSelectionQuickRefinement
  ) -> AIPublishingActionConvergence? {
    let baseStyle: AIPublishingRewriteStyle
    if case .rewriteSelection(let configuration) = convergence {
      baseStyle = configuration.style
    } else {
      baseStyle = .balanced
    }
    let currentCandidate = isTruncated ? nil : trimmedReplacementText.nilIfEmpty

    switch refinement {
    case .regenerate:
      return convergence
    case .shorter:
      return .rewriteSelection(
        AIPublishingRewriteConfiguration(
          operation: .condense,
          style: baseStyle,
          customInstruction: "在当前候选稿基础上进一步精简篇幅，删去铺垫、修饰与冗余词句，保留关键信息、代码与 Markdown 结构。",
          previousCandidate: currentCandidate
        )
      )
    case .moreConversational:
      return .rewriteSelection(
        AIPublishingRewriteConfiguration(
          operation: .polish,
          style: .casual,
          customInstruction: "在当前候选稿基础上改得更自然、口语化、像真人娓娓道来，减少生硬书面语，但保持事实准确。",
          previousCandidate: currentCandidate
        )
      )
    case .custom(let instruction):
      guard let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      else { return nil }
      return .rewriteSelection(
        AIPublishingRewriteConfiguration(
          operation: .rewrite,
          style: baseStyle,
          customInstruction: trimmed,
          previousCandidate: currentCandidate
        )
      )
    }
  }

  public var trimmedReplacementText: String {
    replacementText.trimmedForPublishing
  }

  public var destination: AIPublishingResultDestination {
    kind.resultDestination
  }

  public var canApply: Bool {
    destination == .bodyEdit && !isTruncated
      && !trimmedReplacementText.isEmpty && !isUnchangedReplacement
  }

  public var isUnchangedReplacement: Bool {
    // The editor uses Swift string equality to decide whether to write a mutation.
    application == .replaceRange && trimmedReplacementText == originalText
  }

  public var modelSummary: String? {
    let provider = providerName.trimmedForPublishing
    let resolvedModel = model.trimmedForPublishing
    if !provider.isEmpty && !resolvedModel.isEmpty {
      return "\(provider) · \(resolvedModel)"
    }
    return resolvedModel.nilIfEmpty ?? provider.nilIfEmpty
  }
}

public enum AIPublishingSelectionEditPreviewApplyError: LocalizedError, Equatable {
  case notBodyEdit
  case truncatedResult
  case draftChanged
  case sourceBodyChanged
  case emptyReplacement
  case invalidRange
  case originalTextChanged
  case unchangedReplacement

  public var errorDescription: String? {
    switch self {
    case .notBodyEdit:
      return CoreL10n.text("这类 AI 结果不能应用到正文。")
    case .truncatedResult:
      return AIPublishingTruncationNotice.blockedEdit
    case .draftChanged:
      return CoreL10n.text("当前文章已切换，请重新生成 AI 预览。")
    case .sourceBodyChanged:
      return CoreL10n.text("文章正文已变化，请重新生成 AI 预览。")
    case .emptyReplacement:
      return CoreL10n.text("AI 预览内容为空，未应用。")
    case .invalidRange:
      return CoreL10n.text("原选区已经失效，请重新选择正文。")
    case .originalTextChanged:
      return CoreL10n.text("原选区内容已变化，请重新生成 AI 预览。")
    case .unchangedReplacement:
      return CoreL10n.text("AI 结果与原选区相同，无需替换。")
    }
  }
}

public enum AIPublishingSelectionEditPreviewService {
  /// Captures a chat reply for explicit review without mutating the draft.
  public static func chatReplyPreview(
    for message: AIPublishingChatMessage,
    renderedContent: String,
    knowledgeCitations: [KnowledgeCitation] = [],
    draft: ArticleDraft,
    range: NSRange
  ) -> AIPublishingSelectionEditPreview? {
    let source = draft.bodyMarkdown as NSString
    guard message.role == .assistant, message.allowsDraftAppend, !message.isTruncated,
      message.automationPlan == nil, message.structuredEditPayload == nil,
      message.translationDraftPlan == nil,
      !message.content.trimmedForPublishing.isEmpty,
      !renderedContent.trimmedForPublishing.isEmpty,
      range.location >= 0, range.location <= source.length,
      range.length > 0, range.length <= source.length - range.location,
      isScalarBoundary(range.location, in: source),
      isScalarBoundary(range.location + range.length, in: source)
    else { return nil }
    return AIPublishingSelectionEditPreview(
      draftID: draft.id,
      sourceBodyMarkdown: draft.bodyMarkdown,
      kind: .rewriteSelection,
      range: range,
      originalText: source.substring(with: range),
      replacementText: renderedContent,
      model: message.model ?? "",
      knowledgeCitations: knowledgeCitations
    )
  }

  public static func apply(
    _ preview: AIPublishingSelectionEditPreview,
    to draft: ArticleDraft
  ) throws -> ArticleDraft {
    guard preview.destination == .bodyEdit else {
      throw AIPublishingSelectionEditPreviewApplyError.notBodyEdit
    }
    guard !preview.isTruncated else {
      throw AIPublishingSelectionEditPreviewApplyError.truncatedResult
    }
    guard preview.draftID == draft.id else {
      throw AIPublishingSelectionEditPreviewApplyError.draftChanged
    }
    guard preview.sourceBodyMarkdown.utf16.elementsEqual(draft.bodyMarkdown.utf16) else {
      throw AIPublishingSelectionEditPreviewApplyError.sourceBodyChanged
    }

    let replacement = preview.trimmedReplacementText
    guard !replacement.isEmpty else {
      throw AIPublishingSelectionEditPreviewApplyError.emptyReplacement
    }

    let source = draft.bodyMarkdown as NSString
    guard preview.range.location >= 0,
      preview.range.location <= source.length,
      preview.range.length >= 0,
      preview.range.length <= source.length - preview.range.location
    else {
      throw AIPublishingSelectionEditPreviewApplyError.invalidRange
    }
    let rangeEnd = NSMaxRange(preview.range)
    guard isScalarBoundary(preview.range.location, in: source),
      isScalarBoundary(rangeEnd, in: source)
    else {
      throw AIPublishingSelectionEditPreviewApplyError.invalidRange
    }

    if preview.range.length > 0 {
      let selectedText = source.substring(with: preview.range)
      guard selectedText.utf16.elementsEqual(preview.originalText.utf16) else {
        throw AIPublishingSelectionEditPreviewApplyError.originalTextChanged
      }
    }
    guard !preview.isUnchangedReplacement else {
      throw AIPublishingSelectionEditPreviewApplyError.unchangedReplacement
    }

    var updated = draft
    switch preview.application {
    case .replaceRange:
      updated.bodyMarkdown = source.replacingCharacters(in: preview.range, with: replacement)
    case .insertAfterRange:
      let insertion = formattedInsertion(
        replacement,
        in: source,
        at: rangeEnd,
        preferredLeadingBreaks: preview.range.length > 0 ? 2 : 0
      )
      updated.bodyMarkdown = source.replacingCharacters(
        in: NSRange(location: rangeEnd, length: 0),
        with: insertion
      )
    case .insertAtRange:
      let insertion = formattedInsertion(
        replacement,
        in: source,
        at: preview.range.location,
        preferredLeadingBreaks: 0
      )
      updated.bodyMarkdown = source.replacingCharacters(
        in: NSRange(location: preview.range.location, length: 0),
        with: insertion
      )
    }
    guard updated.bodyMarkdown != draft.bodyMarkdown else {
      throw AIPublishingSelectionEditPreviewApplyError.unchangedReplacement
    }
    return updated
  }

  private static func isScalarBoundary(_ location: Int, in source: NSString) -> Bool {
    // A trailing surrogate starts inside a scalar encoded as two UTF-16 code units.
    location == source.length || !(0xDC00...0xDFFF).contains(source.character(at: location))
  }

  private static func formattedInsertion(
    _ text: String,
    in source: NSString,
    at location: Int,
    preferredLeadingBreaks: Int
  ) -> String {
    var insertion = text
    if location > 0 {
      let prefix = source.substring(to: location)
      if !prefix.hasSuffix("\n") {
        insertion = String(repeating: "\n", count: max(1, preferredLeadingBreaks)) + insertion
      }
    }
    if location < source.length {
      let suffix = source.substring(from: location)
      if !suffix.hasPrefix("\n") {
        insertion += "\n"
      }
    }
    return insertion
  }
}
