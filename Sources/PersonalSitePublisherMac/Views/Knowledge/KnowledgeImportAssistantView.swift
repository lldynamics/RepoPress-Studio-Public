import AppKit
import PublishingKnowledgeCore
import SwiftUI

struct KnowledgeImportAssistantView: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  @ObservedObject var knowledge: KnowledgeStore
  let initialSourceURLs: [URL]
  let importDestination: KnowledgeImportDestination
  @Environment(\.dismiss) private var dismiss
  @State private var webURLText = ""
  @State private var preview: KnowledgeImportPreview?
  @State private var performsPDFOCR = true
  @State private var performsImageOCR = true
  @State private var isAnalyzing = false
  @State private var isCancellingAnalysis = false
  @State private var analysisProgress: KnowledgeImportProgress?
  @State private var isCommitting = false
  @State private var statusMessage: WorkbenchStatePresentation?
  @State private var analysisTask: Task<Void, Never>?
  @State private var analysisGeneration = UUID()
  @State private var isFileDropTargeted = false
  @State private var didAnalyzeInitialSources = false
  @State private var selectedCandidateIDs: Set<UUID> = []
  @State private var candidateSearchText = ""
  @State private var showsRemainingCandidates = false
  @State private var showsRemainingWarnings = false
  @State private var completedImportResult: KnowledgeImportResult?
  init(
    knowledge: KnowledgeStore,
    initialSourceURLs: [URL] = [],
    importDestination: KnowledgeImportDestination = .preserveExisting
  ) {
    self.knowledge = knowledge
    self.initialSourceURLs = initialSourceURLs
    self.importDestination = importDestination
  }
  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()

      ScrollView {
        if let completedImportResult {
          KnowledgeImportCompletionSection(result: completedImportResult)
            .padding(WorkbenchSpacing.page)
        } else {
          VStack(alignment: .leading, spacing: 18) {
            sourceSection
            if let preview {
              KnowledgeImportSummarySection(
                preview: preview,
                selectedCandidateIDs: selectedCandidateIDs,
                isDisabled: isAnalyzing || isCommitting,
                onClearPreview: {
                  self.preview = nil
                  selectedCandidateIDs.removeAll()
                  candidateSearchText = ""
                  statusMessage = nil
                }
              )
              candidateList(preview)
              KnowledgeImportWarningSection(
                warnings: preview.warnings
                  + preview.candidates
                  .filter { selectedCandidateIDs.contains($0.id) }
                  .flatMap(\.warnings),
                showsRemainingWarnings: $showsRemainingWarnings
              )
            } else {
              WorkbenchStateView(
                presentation: WorkbenchStatePresentation(
                  kind: .empty,
                  icon: "books.vertical"
                ),
                detail: "先提取并预览，再确认保存。预览阶段不会修改资料库索引。"
              )
              .frame(maxWidth: .infinity, minHeight: 260)
            }
          }
          .padding(WorkbenchSpacing.page)
        }
      }

      Divider()
      footer
    }
    .workbenchSheetSize(.wide)
    .onExitCommand { dismiss() }
    .onAppear {
      guard !didAnalyzeInitialSources, !initialSourceURLs.isEmpty else { return }
      didAnalyzeInitialSources = true
      analyzeFileSources(initialSourceURLs)
    }
    .onDisappear {
      analysisTask?.cancel()
      analysisTask = nil
    }
    .onChange(of: selectedCandidateIDs) { _, _ in
      guard let preview, !isAnalyzing, !isCommitting else { return }
      statusMessage = previewStatusPresentation(for: preview)
    }
  }

  private var header: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text("导入资料")
          .font(.workbenchTitle2.weight(.semibold))
        Text("把图片、文章、网页或 PDF 保存到本机资料库并建立检索索引。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      }
      Spacer()
    }
    .padding(WorkbenchSpacing.page)
  }

  private var sourceSection: some View {
    GroupBox(String(localized: "1. 选择来源")) {
      let dropImage = isFileDropTargeted ? "tray.and.arrow.down.fill" : "arrow.down.doc"
      let dropStyle = isFileDropTargeted ? workbenchAccentColor : WorkbenchTheme.secondaryText
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 10) {
          Image(systemName: dropImage)
            .font(.workbenchTitle3)
            .foregroundStyle(dropStyle)
          VStack(alignment: .leading, spacing: 2) {
            Text(
              isFileDropTargeted
                ? String(localized: "释放以生成导入预览")
                : String(localized: "可直接拖入文件或文件夹")
            )
            .font(.workbenchBody.weight(.medium))
            Text(String(localized: "支持拖入多项；分析去重后再确认保存。"))
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
          Spacer()
        }
        .padding(WorkbenchSpacing.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          isFileDropTargeted
            ? AnyShapeStyle(workbenchAccentColor.opacity(0.12))
            : WorkbenchBackgroundStyle.card,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
        .overlay {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
            .stroke(
              isFileDropTargeted ? workbenchAccentColor : Color.primary.opacity(0.14),
              style: StrokeStyle(lineWidth: isFileDropTargeted ? 2 : 1, dash: [6, 4])
            )
        }
        .dropDestination(for: URL.self) { urls, _ in
          handleDroppedURLs(urls)
        } isTargeted: { isTargeted in
          isFileDropTargeted = isTargeted
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("拖放资料文件或文件夹"))
        .accessibilityHint(Text("释放后生成导入预览，不会立即保存"))

        Divider()
        HStack {
          VStack(alignment: .leading, spacing: 3) {
            Text("本地文件或文件夹")
              .font(.workbenchBody.weight(.medium))
            Text("支持常见图片、Markdown、TXT、HTML 及 PDF 文档。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
            Text("图片按原文件保存并保留元数据；OCR 不修改原图。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
          Spacer()
          Button {
            chooseFileSource()
          } label: {
            Label(String(localized: "选择文件…"), systemImage: "folder.badge.plus")
          }
          .disabled(isAnalyzing || isCommitting)
        }

        Divider()
        Toggle(isOn: $performsPDFOCR) {
          VStack(alignment: .leading, spacing: 3) {
            Text("识别扫描版 PDF")
              .font(.workbenchBody.weight(.medium))
            Text("仅对没有文字层的页面使用本机 Vision OCR；一次最多处理 200 页。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
        }
        .disabled(isAnalyzing || isCommitting)

        Toggle(isOn: $performsImageOCR) {
          VStack(alignment: .leading, spacing: 3) {
            Text("识别图片中的文字")
              .font(.workbenchBody.weight(.medium))
            Text("只在本机使用 Vision OCR；不会上传原图。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
        }
        .disabled(isAnalyzing || isCommitting)

        Divider()

        HStack(alignment: .center, spacing: 10) {
          TextField("https://example.com/article", text: $webURLText)
            .textFieldStyle(.roundedBorder)
            .onSubmit {
              if webURL != nil && !isAnalyzing && !isCommitting {
                analyzeWebURL()
              }
            }
            .accessibilityLabel("网页地址")

          if webURLText.isEmpty {
            Button {
              if let pasted = NSPasteboard.general.string(forType: .string)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !pasted.isEmpty
              {
                webURLText = pasted
              }
            } label: {
              Label("粘贴地址", systemImage: "doc.on.clipboard")
            }
            .disabled(isAnalyzing || isCommitting)
            .accessibilityIdentifier("knowledge-import-paste-url")
          } else {
            Button {
              webURLText = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.workbenchSecondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("清空网页地址")
            .disabled(isAnalyzing || isCommitting)
            .accessibilityIdentifier("knowledge-import-clear-url")
          }

          Button {
            analyzeWebURL()
          } label: {
            Label("读取网页", systemImage: "globe")
          }
          .disabled(webURL == nil || isAnalyzing || isCommitting)
        }

        if let hint = KnowledgeImportWebURLHelper.validationHint(for: webURLText) {
          HStack(spacing: WorkbenchSpacing.control) {
            Label(hint, systemImage: "exclamationmark.triangle")
              .font(.workbenchMetadata)
              .foregroundStyle(WorkbenchTheme.warning)
            if let fixed = KnowledgeImportWebURLHelper.normalizedHTTPSCandidate(for: webURLText) {
              Spacer(minLength: 0)
              Button("转为 HTTPS 地址") {
                webURLText = fixed
              }
              .controlSize(.small)
              .accessibilityIdentifier("knowledge-import-fix-https")
            }
          }
        }

        if isAnalyzing {
          WorkbenchStateView(
            presentation: WorkbenchStatePresentation(
              kind: .loading(
                detail: KnowledgeImportAnalysisPresentation.detail(
                  progress: analysisProgress, isCancelling: isCancellingAnalysis
                )
              )
            ),
            density: .inline,
            actions: WorkbenchStateActions(
              primary: WorkbenchStateAction(
                title: "取消分析",
                systemImage: "xmark",
                role: .cancel,
                action: cancelAnalysis
              )
            )
          )
          if let analysisProgress, case .recognizingPDFPage = analysisProgress {
            Text("首次识别可能需要较长时间；取消后会在当前页面返回时停止。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
        }
        if let statusMessage {
          WorkbenchStateView(presentation: statusMessage, density: .inline)
            .accessibilityLabel(Text(verbatim: statusMessage.announcementText))
            .accessibilityIdentifier("knowledge-import-status")
        }
      }
      .padding(.top, WorkbenchSpacing.tight)
    }
  }

  private func candidateList(_ preview: KnowledgeImportPreview) -> some View {
    let query = candidateSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    let visibleCandidates =
      query.isEmpty
      ? preview.candidates
      : preview.candidates.filter { $0.title.localizedCaseInsensitiveContains(query) }
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Text("3. 内容预览")
          .font(.workbenchHeadline)
        Text("已选择 \(selectedCandidateIDs.count)/\(preview.candidates.count)")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Spacer()
        Button("全选") {
          selectedCandidateIDs = Set(preview.candidates.map(\.id))
        }
        .buttonStyle(.link)
        .disabled(
          isCommitting
            || isAnalyzing
            || selectedCandidateIDs.count == preview.candidates.count
        )
        Button("全部取消") {
          selectedCandidateIDs.removeAll()
        }
        .buttonStyle(.link)
        .disabled(isCommitting || isAnalyzing || selectedCandidateIDs.isEmpty)
      }

      if preview.candidates.count > 3 {
        HStack(spacing: WorkbenchSpacing.icon) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.workbenchSecondary)
            .accessibilityHidden(true)
          TextField("筛选候选资料标题", text: $candidateSearchText)
            .textFieldStyle(.plain)
            .accessibilityLabel("筛选候选资料标题")
            .accessibilityIdentifier("knowledge-import-candidate-search")
          if !candidateSearchText.isEmpty {
            Button {
              candidateSearchText = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.workbenchSecondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("清空搜索词")
          }
        }
        .padding(.horizontal, WorkbenchSpacing.control)
        .padding(.vertical, WorkbenchSpacing.icon)
        .background(
          WorkbenchBackgroundStyle.card,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
      }

      ForEach(visibleCandidates.prefix(KnowledgeImportSelectionPresentation.initialCandidateLimit))
      {
        candidate in
        KnowledgeImportCandidateRow(
          candidate: candidate,
          isSelected: candidateSelectionBinding(candidate.id),
          isDisabled: isCommitting || isAnalyzing
        )
      }
      let remainingCandidates = visibleCandidates.dropFirst(
        KnowledgeImportSelectionPresentation.initialCandidateLimit
      )
      if !remainingCandidates.isEmpty {
        DisclosureGroup(isExpanded: $showsRemainingCandidates) {
          LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(remainingCandidates) { candidate in
              KnowledgeImportCandidateRow(
                candidate: candidate,
                isSelected: candidateSelectionBinding(candidate.id),
                isDisabled: isCommitting || isAnalyzing
              )
            }
          }
          .padding(.top, WorkbenchSpacing.control)
        } label: {
          Text("查看其余 \(remainingCandidates.count) 条资料")
            .font(.workbenchBody.weight(.medium))
        }
        .padding(WorkbenchSpacing.card)
        .background(
          WorkbenchBackgroundStyle.card,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        )
        Text("其余资料默认已勾选；展开后可逐项取消，再确认导入。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    }
  }

  private func candidateSelectionBinding(_ candidateID: UUID) -> Binding<Bool> {
    Binding(
      get: { selectedCandidateIDs.contains(candidateID) },
      set: { isSelected in
        if isSelected {
          selectedCandidateIDs.insert(candidateID)
        } else {
          selectedCandidateIDs.remove(candidateID)
        }
      }
    )
  }

  private var footer: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      if completedImportResult == nil {
        Text("只会保存已勾选的内容；搜索索引在本机建立。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Spacer(minLength: 0)
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .disabled(isCommitting)
        if let preview {
          let selectedPreview = KnowledgeImportSelectionPresentation.selectedPreview(
            from: preview, selectedCandidateIDs: selectedCandidateIDs)
          Button {
            commit(selectedPreview)
          } label: {
            Label(
              isCommitting
                ? String(localized: "正在建立索引")
                : String(
                  format: String(localized: "确认导入 %@ 条"), "\(selectedPreview.importableCount)"),
              systemImage: isCommitting ? "hourglass" : "tray.and.arrow.down.fill")
          }
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .disabled(isCommitting || isAnalyzing || selectedPreview.importableCount == 0)
        }
      } else {
        Spacer(minLength: 0)
        Button("完成") { dismiss() }
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(WorkbenchSpacing.content)
  }

  private var webURL: URL? {
    guard let url = URL(string: webURLText.trimmedForPublishing),
      url.scheme?.lowercased() == "https"
    else { return nil }
    return url
  }

  private func chooseFileSource() {
    Task { @MainActor in
      let urls = await KnowledgeSelectionPanel.chooseSources()
      guard !urls.isEmpty else { return }
      analyzeFileSources(urls)
    }
  }

  @discardableResult
  private func handleDroppedURLs(_ urls: [URL]) -> Bool {
    let fileURLs = normalizedFileURLs(urls)
    guard !fileURLs.isEmpty, !isAnalyzing, !isCommitting else { return false }
    isFileDropTargeted = false
    analyzeFileSources(fileURLs)
    return true
  }

  private func analyzeFileSources(_ urls: [URL]) {
    let fileURLs = normalizedFileURLs(urls)
    guard !fileURLs.isEmpty else {
      statusMessage = WorkbenchStatePresentation(
        kind: .failure(reason: String(localized: "请拖入本机文件或文件夹。"))
      )
      return
    }
    analyze { generation in
      return try await knowledge.makeImportPreview(
        sourceURLs: fileURLs,
        options: KnowledgeImportOptions(
          performsPDFOCR: performsPDFOCR,
          performsImageOCR: performsImageOCR,
          maximumPDFOCRPageCount: 200
        ),
        progress: { progress in
          Task { @MainActor in
            guard analysisGeneration == generation, isAnalyzing, !isCancellingAnalysis else {
              return
            }
            analysisProgress = progress
          }
        }
      )
    }
  }

  private func normalizedFileURLs(_ urls: [URL]) -> [URL] {
    var seenPaths = Set<String>()
    return urls.compactMap { url in
      guard url.isFileURL else { return nil }
      let standardizedURL = url.standardizedFileURL
      return seenPaths.insert(standardizedURL.path).inserted ? standardizedURL : nil
    }
  }

  private func analyzeWebURL() {
    guard let webURL else { return }
    analyze { _ in
      try await knowledge.makeWebImportPreview(url: webURL)
    }
  }

  private func cancelAnalysis() {
    guard isAnalyzing, !isCancellingAnalysis else { return }
    isCancellingAnalysis = true
    analysisTask?.cancel()
    statusMessage = nil
  }

  private func analyze(
    _ operation: @escaping @MainActor (UUID) async throws -> KnowledgeImportPreview
  ) {
    analysisTask?.cancel()
    let generation = UUID()
    analysisGeneration = generation
    isAnalyzing = true
    isCancellingAnalysis = false
    analysisProgress = nil
    statusMessage = nil
    analysisTask = Task {
      defer {
        if analysisGeneration == generation {
          isAnalyzing = false
          isCancellingAnalysis = false
          analysisProgress = nil
          analysisTask = nil
        }
      }
      do {
        let generatedPreview = try await operation(generation)
        try Task.checkCancellation()
        guard analysisGeneration == generation else { return }
        preview = generatedPreview
        selectedCandidateIDs = Set(generatedPreview.candidates.map(\.id))
        showsRemainingCandidates = false
        showsRemainingWarnings = false
        statusMessage = previewStatusPresentation(for: generatedPreview)
      } catch is CancellationError {
        return
      } catch {
        guard analysisGeneration == generation else { return }
        preview = nil
        selectedCandidateIDs.removeAll()
        showsRemainingCandidates = false
        showsRemainingWarnings = false
        statusMessage = WorkbenchStatePresentation(
          kind: .failure(reason: error.localizedDescription)
        )
      }
    }
  }

  private func commit(_ preview: KnowledgeImportPreview) {
    guard completedImportResult == nil, !isCommitting else { return }
    isCommitting = true
    statusMessage = nil
    Task {
      defer { isCommitting = false }
      do {
        let result = try await knowledge.commit(preview, destination: importDestination)
        completedImportResult = result
      } catch {
        statusMessage = WorkbenchStatePresentation(
          kind: .failure(reason: error.localizedDescription)
        )
      }
    }
  }

  private func previewStatusPresentation(
    for preview: KnowledgeImportPreview
  ) -> WorkbenchStatePresentation {
    let selectedPreview = KnowledgeImportSelectionPresentation.selectedPreview(
      from: preview,
      selectedCandidateIDs: selectedCandidateIDs
    )
    guard selectedPreview.importableCount > 0 else {
      return WorkbenchStatePresentation(
        kind: .unavailable(
          reason: String(localized: "当前没有可导入的已选资料。")
        )
      )
    }
    return WorkbenchStatePresentation(
      kind: .awaitingConfirmation(
        detail: String(localized: "预览已生成，请检查后确认导入。")
      )
    )
  }

}
