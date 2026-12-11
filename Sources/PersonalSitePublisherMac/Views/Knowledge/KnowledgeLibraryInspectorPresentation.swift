import Foundation
import PublishingCoreSupport
import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeSourceHistoryPresentation: Identifiable {
  let id = UUID()
  let documentID: UUID
  let preparesLocalRepairOnAppear: Bool
}

struct KnowledgeLibraryInspectorPresentationState {
  var metadataDocument: KnowledgeDocument?
  var annotationDraft: KnowledgeAnnotation?
  var sourceHistory: KnowledgeSourceHistoryPresentation?
  var noteEditor: KnowledgeNote?

  mutating func editMetadata(for document: KnowledgeDocument) {
    metadataDocument = document
  }

  mutating func addAnnotation(to document: KnowledgeDocument) {
    annotationDraft = KnowledgeAnnotation(
      documentID: document.id,
      revisionID: document.currentRevisionID,
      note: ""
    )
  }

  mutating func annotateSearchResult(
    _ result: KnowledgeSearchResult?,
    in document: KnowledgeDocument
  ) {
    guard let result else {
      addAnnotation(to: document)
      return
    }
    annotationDraft = KnowledgeAnnotation(
      documentID: document.id,
      revisionID: result.chunk.revisionID,
      chunkID: result.chunk.id,
      locator: result.chunk.locator?.nilIfEmpty ?? result.chunk.headingPath?.nilIfEmpty,
      highlightedText: String(result.chunk.content.prefix(4_000)),
      note: ""
    )
  }

  mutating func editAnnotation(_ annotation: KnowledgeAnnotation) {
    annotationDraft = annotation
  }

  mutating func openSourceHistory(
    for documentID: UUID,
    preparesLocalRepairOnAppear: Bool = false
  ) {
    sourceHistory = KnowledgeSourceHistoryPresentation(
      documentID: documentID,
      preparesLocalRepairOnAppear: preparesLocalRepairOnAppear
    )
  }

  mutating func dismissAll() {
    metadataDocument = nil
    annotationDraft = nil
    sourceHistory = nil
    noteEditor = nil
  }
}

private struct KnowledgeLibraryInspectorSheetPresenter: ViewModifier {
  let knowledge: KnowledgeStore
  @Binding var presentation: KnowledgeLibraryInspectorPresentationState

  func body(content: Content) -> some View {
    content
      .sheet(item: $presentation.metadataDocument) { document in
        KnowledgeMetadataEditorView(document: document) { metadata in
          await knowledge.updateMetadata(documentID: document.id, metadata: metadata)
        }
      }
      .sheet(item: $presentation.annotationDraft) { annotation in
        KnowledgeAnnotationEditorView(annotation: annotation) { updated in
          await knowledge.saveAnnotation(updated)
        }
      }
      .sheet(item: $presentation.sourceHistory) { sourceHistory in
        KnowledgeSourceHistoryView(
          knowledge: knowledge,
          documentID: sourceHistory.documentID,
          preparesLocalRepairOnAppear: sourceHistory.preparesLocalRepairOnAppear
        )
      }
      .sheet(item: $presentation.noteEditor) { note in
        KnowledgeNoteEditorView(
          note: note,
          expectedContentRevision: knowledge.noteEditRevision(note),
          onSave: { updated, expectedRevision in
            await knowledge.saveNoteEditorDraft(updated, expectedContentRevision: expectedRevision)
          },
          onCreateConflictCopy: { copy in
            guard let saved = await knowledge.createNote(copy) else { return nil }
            return (saved, knowledge.noteEditRevision(saved))
          }
        )
      }
  }
}

extension View {
  func knowledgeLibraryInspectorSheets(
    knowledge: KnowledgeStore,
    presentation: Binding<KnowledgeLibraryInspectorPresentationState>
  ) -> some View {
    modifier(
      KnowledgeLibraryInspectorSheetPresenter(
        knowledge: knowledge,
        presentation: presentation
      )
    )
  }
}

struct KnowledgeCorpusRoleControlView: View {
  @ObservedObject var knowledge: KnowledgeStore
  let document: KnowledgeDocument

  var body: some View {
    let role = knowledge.corpusRole(for: document)
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.icon) {
        Label("AI 语料角色", systemImage: role.systemImage)
          .font(.workbenchBody.weight(.semibold))
        Spacer(minLength: 4)
        Text(role.localizedShortDisplayName)
          .font(.workbenchMetadata.weight(.medium))
          .foregroundStyle(role.badgeColor)
      }

      Picker(
        "AI 语料角色",
        selection: Binding(
          get: { knowledge.corpusRole(for: document) },
          set: { nextRole in
            Task { await knowledge.setCorpusRole(nextRole, documentID: document.id) }
          }
        )
      ) {
        ForEach(KnowledgeCorpusRole.allCases) { option in
          Text(option.localizedShortDisplayName).tag(option)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .disabled(knowledge.isBusy)
      .accessibilityLabel("选择这条资料的 AI 语料角色")
      .accessibilityIdentifier("knowledge-corpus-role-picker")

      Text(role.localizedDetail)
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(WorkbenchSpacing.card)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
    )
    .accessibilityElement(children: .contain)
  }
}

struct KnowledgeDocumentInPageFindBar: View {
  @Binding var query: String
  let matchCount: Int
  let currentMatchIndex: Int
  let onPrevious: () -> Void
  let onNext: () -> Void
  let onClose: () -> Void
  @FocusState private var isFocused: Bool

  var body: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)

      TextField("在当前资料中查找…", text: $query)
        .textFieldStyle(.plain)
        .focused($isFocused)
        .onSubmit(onNext)
        .accessibilityLabel("在当前资料中查找")
        .accessibilityIdentifier("knowledge-detail-find-field")

      if !query.trimmedForPublishing.isEmpty {
        Text(matchCount == 0 ? "0 处匹配" : "\(currentMatchIndex + 1) / \(matchCount)")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
          .fixedSize()
      }

      Button(action: onPrevious) {
        Image(systemName: "chevron.up")
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .disabled(matchCount == 0)
      .help("上一处匹配")
      .accessibilityLabel("上一处匹配")

      Button(action: onNext) {
        Image(systemName: "chevron.down")
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .disabled(matchCount == 0)
      .help("下一处匹配")
      .accessibilityLabel("下一处匹配")

      Button(action: onClose) {
        Image(systemName: "xmark")
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .help("关闭文内查找")
      .accessibilityLabel("关闭文内查找")
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.control)
    .background(WorkbenchBackgroundStyle.card)
    .onAppear { isFocused = true }
    .onExitCommand(perform: onClose)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("knowledge-detail-find-bar")
  }
}

enum KnowledgeContentPresentation: Hashable { case cleaned, original }

struct KnowledgeReaderBlockRequest: Hashable {
  let documentID: UUID?
  let revisionID: UUID?
  let contentPresentation: KnowledgeContentPresentation
  let searchResultID: UUID?
  let isLoading: Bool
}

struct KnowledgeReaderScrollTarget: Hashable {
  var resultID: UUID
  var blockID: Int
}

extension KnowledgeLibraryDetailView {
  func copyBlockCitation(
    _ block: KnowledgeDocumentBlock,
    document: KnowledgeDocument
  ) {
    let location = blockLocator(block)
    let source: String =
      if let sourceURL = document.sourceURL, !sourceURL.isFileURL {
        "[\(document.title)](\(sourceURL.absoluteString))"
      } else {
        document.title
      }
    let citation = "> \(block.text.trimmedForPublishing)\n\n— \(source)，\(location)"
    _ = ClipboardWriter.copy(
      citation,
      successMessage: String(
        format: String(localized: "已复制“%@”的引用片段。"),
        document.title
      )
    ) { message in
      EditorAccessibilityAnnouncementCenter.announce(message, priority: .low)
    }
  }

  func blockLocator(_ block: KnowledgeDocumentBlock) -> String {
    switch block.kind {
    case .heading, .locator:
      return block.text
    default:
      return "正文第 \(block.id + 1) 段"
    }
  }

  func readingStatsLabel(for document: KnowledgeDocument) -> String {
    guard document.kind == .webpage else {
      return ByteCountFormatter.string(fromByteCount: document.sourceByteCount, countStyle: .file)
    }
    let text = displayedContentText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
      return String(localized: "正文尚未提取")
    }
    let scalars = text.unicodeScalars
    let cjkCount = scalars.reduce(into: 0) { count, scalar in
      if (0x2E80...0x9FFF).contains(scalar.value)
        || (0xF900...0xFAFF).contains(scalar.value)
      {
        count += 1
      }
    }
    let nonCJKWords =
      text
      .components(separatedBy: .whitespacesAndNewlines)
      .filter { token in
        token.unicodeScalars.contains { scalar in
          !(0x2E80...0x9FFF).contains(scalar.value)
            && !(0xF900...0xFAFF).contains(scalar.value)
        }
      }
      .count
    let wordCount = max(1, cjkCount + nonCJKWords)
    let minutes = max(1, Int(ceil(Double(wordCount) / 300.0)))
    return String(
      format: String(localized: "%lld 字 · 约 %lld 分钟阅读"),
      wordCount,
      minutes
    )
  }

  var selectedReadingFontFamily: ReaderFontFamily {
    ReaderFontFamily(rawValue: readingFontFamilyRawValue)
      ?? ReaderTypographyConfiguration.defaultFontFamily
  }

  var selectedReadingFontFamilyBinding: Binding<ReaderFontFamily> {
    Binding(
      get: { selectedReadingFontFamily },
      set: { readingFontFamilyRawValue = $0.rawValue }
    )
  }

  var selectedReadingTextAlignment: ReaderTextAlignment {
    ReaderTextAlignment(rawValue: readingTextAlignmentRawValue)
      ?? ReaderTypographyConfiguration.defaultTextAlignment
  }

  var selectedReadingTextAlignmentBinding: Binding<ReaderTextAlignment> {
    Binding(
      get: { selectedReadingTextAlignment },
      set: { readingTextAlignmentRawValue = $0.rawValue }
    )
  }

  var selectedReadingCodeHighlightTheme: ReaderCodeHighlightTheme {
    ReaderCodeHighlightTheme(rawValue: readingCodeHighlightThemeRawValue)
      ?? ReaderTypographyConfiguration.defaultCodeHighlightTheme
  }

  var selectedReadingCodeHighlightThemeBinding: Binding<ReaderCodeHighlightTheme> {
    Binding(
      get: { selectedReadingCodeHighlightTheme },
      set: { readingCodeHighlightThemeRawValue = $0.rawValue }
    )
  }
}
