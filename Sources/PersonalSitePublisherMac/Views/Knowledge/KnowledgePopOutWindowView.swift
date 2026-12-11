import AppKit
import Foundation
import PublishingKnowledgeCore
import PublishingWorkbenchCore
import SwiftUI

/// A read-only document surface for a separately opened reference window.
/// Its identity is the supplied document ID; it never uses or changes the
/// library's global selection.
struct KnowledgePopOutWindowView: View {
  let store: WorkbenchStore
  @ObservedObject var knowledge: KnowledgeStore
  let documentID: UUID

  @State private var presentation: Presentation = .loading
  @State private var readerBlocks: [KnowledgeDocumentBlock] = []
  @State private var originalFileURL: URL?
  @State private var searchText = ""
  @State private var didCopyCitation = false
  @State private var didCopyFullText = false
  @State private var retryID = UUID()
  @State private var annotationDraft: KnowledgeAnnotation?
  @AppStorage(ReaderTypographyConfiguration.fontSizeKey)
  private var readingFontSize = ReaderTypographyConfiguration.defaultFontSize
  @AppStorage(ReaderTypographyConfiguration.lineSpacingKey)
  private var readingLineSpacing = ReaderTypographyConfiguration.defaultLineSpacing
  @AppStorage(ReaderTypographyConfiguration.paragraphSpacingKey)
  private var readingParagraphSpacing = ReaderTypographyConfiguration.defaultParagraphSpacing
  @AppStorage(ReaderTypographyConfiguration.fontFamilyKey)
  private var readingFontFamilyRawValue = ReaderTypographyConfiguration.defaultFontFamily.rawValue
  @AppStorage(ReaderTypographyConfiguration.textAlignmentKey)
  private var readingTextAlignmentRawValue = ReaderTypographyConfiguration.defaultTextAlignment
    .rawValue
  @AppStorage(ReaderTypographyConfiguration.codeHighlightThemeKey)
  private var readingCodeHighlightThemeRawValue = ReaderTypographyConfiguration
    .defaultCodeHighlightTheme.rawValue

  init(store: WorkbenchStore, knowledge: KnowledgeStore, documentID: UUID) {
    self.store = store
    self.knowledge = knowledge
    self.documentID = documentID
  }

  var body: some View {
    Group {
      switch presentation {
      case .loading:
        ProgressView("正在读取参考资料…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)

      case .document(let document, let text):
        documentView(document: document, text: text)

      case .missing:
        unavailableView(
          title: String(localized: "资料已删除"),
          message: String(localized: "这份参考资料已不在资料库中。"),
          systemImage: "trash"
        )

      case .archived(let title):
        unavailableView(
          title: String(localized: "资料已归档"),
          message: String(
            format: String(localized: "“%@”已归档，无法继续作为独立参考资料显示。"),
            title
          ),
          systemImage: "archivebox"
        )

      case .failure(let message):
        VStack(alignment: .leading, spacing: 12) {
          Label("参考资料读取失败", systemImage: "exclamationmark.triangle")
            .font(.workbenchHeadline)
            .foregroundStyle(WorkbenchTheme.risk)
          Text(message)
            .foregroundStyle(.workbenchSecondary)
            .textSelection(.enabled)
          Button("重新读取") {
            retryID = UUID()
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(WorkbenchSpacing.spacious + WorkbenchSpacing.control)
      }
    }
    .frame(minWidth: 420, minHeight: 360)
    .navigationTitle(windowTitle)
    .task(id: taskID) {
      await loadPresentation(for: taskID)
    }
    .sheet(item: $annotationDraft) { annotation in
      KnowledgeAnnotationEditorView(annotation: annotation) { updated in
        await knowledge.saveAnnotation(updated)
      }
    }
  }

  @ViewBuilder
  private func documentView(document: KnowledgeDocument, text: String) -> some View {
    let matchingBlocks = filteredBlocks(for: searchText)
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        VStack(alignment: .leading, spacing: 5) {
          Label(document.kind.localizedDisplayName, systemImage: document.kind.systemImage)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          Text(document.title)
            .font(.workbenchTitle2.weight(.semibold))
            .textSelection(.enabled)
          HStack(spacing: WorkbenchSpacing.icon) {
            let role = knowledge.corpusRole(for: document)
            Label(role.localizedShortDisplayName, systemImage: role.systemImage)
              .font(.workbenchMetadata.weight(.medium))
              .foregroundStyle(role.badgeColor)
              .padding(.horizontal, WorkbenchSpacing.tight)
              .padding(.vertical, 2)
              .background(role.badgeColor.opacity(0.12), in: Capsule())
            if let folderPath = knowledge.folderDisplayPath(for: document.folderID) {
              Label(folderPath, systemImage: "folder")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
            }
            if !document.sourceName.isEmpty {
              Text(document.sourceName)
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
                .textSelection(.enabled)
            }
          }
        }

        documentToolbar(document: document, text: text, matchingCount: matchingBlocks.count)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(WorkbenchSpacing.page)

      Divider()

      ScrollView {
        if document.kind == .image {
          KnowledgeImageDocumentView(
            imageURL: originalFileURL,
            title: document.title,
            sourceName: document.sourceName,
            ocrText: text,
            highlightedAnchor: nil
          )
          .padding(WorkbenchSpacing.spacious)
        } else if readerBlocks.isEmpty {
          unavailableView(
            title: String(localized: "没有可显示正文"),
            message: String(localized: "资料已保存，但没有可供阅读的正文。"),
            systemImage: "doc.text.magnifyingglass"
          )
          .padding(WorkbenchSpacing.spacious + WorkbenchSpacing.control)
        } else if matchingBlocks.isEmpty {
          EmptyStateView(
            title: "没有匹配的段落",
            systemImage: "magnifyingglass",
            density: .compactPane,
            actionTitle: "清空搜索词",
            actionSystemImage: "xmark.circle"
          ) {
            searchText = ""
          }
          .padding(WorkbenchSpacing.spacious)
        } else {
          let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
          KnowledgeDocumentReader(
            blocks: matchingBlocks,
            isLoading: false,
            errorMessage: nil,
            highlightedBlockID: nil,
            highlightTerms: trimmedSearch.isEmpty ? [] : [trimmedSearch],
            fontSize: readingFontSize,
            lineSpacing: readingLineSpacing,
            paragraphSpacing: readingParagraphSpacing,
            fontFamily: ReaderFontFamily(rawValue: readingFontFamilyRawValue)
              ?? ReaderTypographyConfiguration.defaultFontFamily,
            textAlignment: ReaderTextAlignment(rawValue: readingTextAlignmentRawValue)
              ?? ReaderTypographyConfiguration.defaultTextAlignment,
            codeHighlightTheme: ReaderCodeHighlightTheme(
              rawValue: readingCodeHighlightThemeRawValue)
              ?? ReaderTypographyConfiguration.defaultCodeHighlightTheme,
            retry: { retryID = UUID() },
            onAnnotateBlock: { block in
              annotationDraft = KnowledgeAnnotation(
                documentID: document.id,
                revisionID: document.currentRevisionID,
                locator: block.kind == .locator ? block.text : "正文第 \(block.id + 1) 段",
                highlightedText: String(block.text.prefix(4_000)),
                note: ""
              )
            },
            onCopyBlockCitation: { block in
              let citation = "> \(block.text)\n— \(document.title)"
              ClipboardWriter.copy(citation, successMessage: String(localized: "已复制段落引用。")) {
                EditorAccessibilityAnnouncementCenter.announce($0)
              }
            }
          )
          .frame(maxWidth: 900, alignment: .leading)
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(WorkbenchSpacing.spacious)
        }
      }
      .accessibilityIdentifier("knowledge-pop-out-reader")
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("knowledge-pop-out-window")
  }

  private func documentToolbar(
    document: KnowledgeDocument,
    text: String,
    matchingCount: Int
  ) -> some View {
    let hasSearch = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let matchCountText = matchingCount.formatted()
    return HStack(spacing: WorkbenchSpacing.control) {
      if document.kind != .image && !readerBlocks.isEmpty {
        HStack(spacing: WorkbenchSpacing.icon) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.workbenchSecondary)
            .accessibilityHidden(true)
          TextField("在资料正文内筛选段落", text: $searchText)
            .textFieldStyle(.plain)
            .accessibilityLabel("在资料正文内筛选段落")
            .accessibilityIdentifier("knowledge-pop-out-search")
          if !searchText.isEmpty {
            Button {
              searchText = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.workbenchSecondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
            .help("清空搜索词")
            .accessibilityLabel("清空搜索词")
            .accessibilityIdentifier("knowledge-pop-out-search-clear")
          }
        }
        .padding(.horizontal, WorkbenchSpacing.control)
        .padding(.vertical, WorkbenchSpacing.icon)
        .frame(maxWidth: 260)
        .background(
          WorkbenchBackgroundStyle.control,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )

        if hasSearch {
          Text("匹配 \(matchCountText) 段")
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
        }
      }

      Spacer(minLength: 0)

      if document.kind != .image && !readerBlocks.isEmpty {
        ReaderTypographyMenu(
          fontSize: $readingFontSize,
          lineSpacing: $readingLineSpacing,
          paragraphSpacing: $readingParagraphSpacing,
          fontFamily: Binding(
            get: {
              ReaderFontFamily(rawValue: readingFontFamilyRawValue)
                ?? ReaderTypographyConfiguration.defaultFontFamily
            },
            set: { readingFontFamilyRawValue = $0.rawValue }
          ),
          textAlignment: Binding(
            get: {
              ReaderTextAlignment(rawValue: readingTextAlignmentRawValue)
                ?? ReaderTypographyConfiguration.defaultTextAlignment
            },
            set: { readingTextAlignmentRawValue = $0.rawValue }
          ),
          codeHighlightTheme: Binding(
            get: {
              ReaderCodeHighlightTheme(rawValue: readingCodeHighlightThemeRawValue)
                ?? ReaderTypographyConfiguration.defaultCodeHighlightTheme
            },
            set: { readingCodeHighlightThemeRawValue = $0.rawValue }
          ),
          readingTheme: nil,
          accessibilityIdentifier: "knowledge-pop-out-typography"
        )
        .labelStyle(.iconOnly)
      }

      Button {
        let citation: String
        if let sourceURL = document.sourceURL,
          let scheme = sourceURL.scheme?.lowercased(),
          scheme == "http" || scheme == "https"
        {
          citation = "[\(document.title)](\(sourceURL.absoluteString))"
        } else {
          citation = "《\(document.title)》"
        }
        ClipboardWriter.copy(citation, successMessage: String(localized: "已复制资料引用。")) {
          EditorAccessibilityAnnouncementCenter.announce($0)
        }
        didCopyCitation = true
        Task { @MainActor in
          do { try await Task.sleep(for: .seconds(1.5)) } catch {}
          didCopyCitation = false
        }
      } label: {
        if didCopyCitation {
          Label("已复制引用", systemImage: "checkmark")
            .foregroundStyle(WorkbenchTheme.success)
        } else {
          Label("复制引用", systemImage: "quote.opening")
        }
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .accessibilityIdentifier("knowledge-pop-out-copy-citation")

      if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Button {
          ClipboardWriter.copy(text, successMessage: String(localized: "已复制资料全文。")) {
            EditorAccessibilityAnnouncementCenter.announce($0)
          }
          didCopyFullText = true
          Task { @MainActor in
            do { try await Task.sleep(for: .seconds(1.5)) } catch {}
            didCopyFullText = false
          }
        } label: {
          if didCopyFullText {
            Label("已复制全文", systemImage: "checkmark")
              .foregroundStyle(WorkbenchTheme.success)
          } else {
            Label("复制全文", systemImage: "doc.on.doc")
          }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("knowledge-pop-out-copy-text")
      }

      if let originalFileURL, FileManager.default.fileExists(atPath: originalFileURL.path) {
        Button {
          NSWorkspace.shared.activateFileViewerSelecting([originalFileURL])
        } label: {
          Label("在访达中显示", systemImage: "folder")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("knowledge-pop-out-reveal-in-finder")
      } else if let sourceURL = document.sourceURL,
        let scheme = sourceURL.scheme?.lowercased(),
        scheme == "http" || scheme == "https"
      {
        Button {
          NSWorkspace.shared.open(sourceURL)
        } label: {
          Label("打开原链接", systemImage: "safari")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("knowledge-pop-out-open-source")
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("knowledge-pop-out-toolbar")
  }

  private func filteredBlocks(for rawQuery: String) -> [KnowledgeDocumentBlock] {
    let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return readerBlocks }
    return readerBlocks.filter { block in
      block.text.range(
        of: query,
        options: [.caseInsensitive, .diacriticInsensitive],
        range: nil,
        locale: .autoupdatingCurrent
      ) != nil
    }
  }

  private func unavailableView(
    title: String,
    message: String,
    systemImage: String
  ) -> some View {
    EmptyStateView(
      title: LocalizedStringKey(stringLiteral: title),
      message: LocalizedStringKey(stringLiteral: message),
      systemImage: systemImage,
      density: .fullPage
    )
  }

  private var taskID: TaskID {
    let document = knowledge.documents.first(where: { $0.id == documentID })
    return TaskID(
      documentID: documentID,
      revisionID: document?.currentRevisionID,
      updatedAt: document?.updatedAt,
      isArchived: document?.isArchived,
      retryID: retryID
    )
  }

  private var windowTitle: String {
    if case .document(let document, _) = presentation {
      return document.title
    }
    return String(localized: "独立参考资料")
  }

  @MainActor
  private func loadPresentation(for request: TaskID) async {
    presentation = .loading
    readerBlocks = []
    originalFileURL = nil

    do {
      guard let snapshot = try await knowledge.referenceDocumentSnapshot(documentID: documentID)
      else {
        guard !Task.isCancelled, taskID == request else { return }
        presentation = .missing
        return
      }
      let document = snapshot.document
      guard !document.isArchived else {
        guard !Task.isCancelled, taskID == request else { return }
        presentation = .archived(title: document.title)
        return
      }

      let parsedBlocks = await parseBlocks(
        from: snapshot.normalizedText,
        documentKind: document.kind
      )

      guard !Task.isCancelled, taskID == request else { return }
      readerBlocks = parsedBlocks
      originalFileURL = snapshot.originalFileURL
      presentation = .document(document, text: snapshot.normalizedText)
    } catch {
      guard !Task.isCancelled, taskID == request else { return }
      presentation = .failure(error.localizedDescription)
    }
  }

  private func parseBlocks(
    from text: String,
    documentKind: KnowledgeDocumentKind
  ) async -> [KnowledgeDocumentBlock] {
    guard documentKind != .image, !text.isEmpty else { return [] }
    let parsingTask = Task.detached(priority: .userInitiated) {
      KnowledgeDocumentBlockParser().blocks(in: text)
    }
    return await withTaskCancellationHandler {
      await parsingTask.value
    } onCancel: {
      parsingTask.cancel()
    }
  }
}

extension KnowledgePopOutWindowView {
  fileprivate struct TaskID: Hashable {
    let documentID: UUID
    let revisionID: UUID?
    let updatedAt: Date?
    let isArchived: Bool?
    let retryID: UUID
  }

  fileprivate enum Presentation {
    case loading
    case document(KnowledgeDocument, text: String)
    case missing
    case archived(title: String)
    case failure(String)
  }
}
