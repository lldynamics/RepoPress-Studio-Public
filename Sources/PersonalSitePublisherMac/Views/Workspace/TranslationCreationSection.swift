import PublishingCoreSupport
import PublishingWorkbenchCore
import SwiftUI

struct TranslationCreationSection: View {
  let draft: ArticleDraft
  let store: WorkbenchStore
  @Environment(\.workspaceWindowSession) private var windowSession
  @State private var isPresented = false

  private var linkedTranslations: [ArticleDraft] {
    guard let key = draft.translationKey?.trimmingCharacters(in: .whitespacesAndNewlines),
      !key.isEmpty
    else { return [] }
    return store.drafts.filter {
      $0.id != draft.id
        && $0.siteProfileID == draft.siteProfileID
        && $0.translationKey?.trimmingCharacters(in: .whitespacesAndNewlines) == key
    }
  }

  var body: some View {
    InspectorSection("多语言版本") {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        if !linkedTranslations.isEmpty {
          ForEach(linkedTranslations) { peer in
            linkedTranslationRow(peer)
          }
        }

        Button {
          isPresented = true
        } label: {
          Label("创建译文版本…", systemImage: "character.book.closed")
        }
        .disabled(draft.bodyMarkdown.trimmedForPublishing.isEmpty)
        .accessibilityLabel("创建译文版本")
        .accessibilityIdentifier("create-translation-version")
        .help("选择目标语言，审阅翻译计划后创建独立草稿。")
      }
    }
    .sheet(isPresented: $isPresented) {
      TranslationCreationSheet(
        sourceDraftID: draft.id,
        store: store,
        onCreated: { draftID in
          windowSession?.selectContext(section: .writing, draftID: draftID) { section, selectedID in
            store.selectSection(section)
            store.selectDraft(selectedID)
          }
        },
        onCreatedForSplitComparison: { draftID in
          if let session = windowSession {
            session.openDraftInTab(draft.id, pinned: true) { section, activeID in
              store.selectSection(section)
              _ = store.activateDraftSelectionContext(activeID)
            }
            session.openDraftInSplitComparison(draftID, pinPrimary: true) { section, activeID in
              store.selectSection(section)
              _ = store.activateDraftSelectionContext(activeID)
            }
          } else {
            store.selectSection(.writing)
            store.selectDraft(draftID)
          }
        }
      )
    }
  }

  private func linkedTranslationRow(_ peer: ArticleDraft) -> some View {
    let display = store.privateContentDisplay(for: peer)
    let title =
      display.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? String(localized: "未命名文章")
      : display.title
    return HStack(spacing: WorkbenchSpacing.control) {
      Image(systemName: "character.book.closed")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      Text(title)
        .font(.workbenchMetadata)
        .lineLimit(1)
        .help(title)
      Spacer(minLength: WorkbenchSpacing.tight)
      Button("打开") {
        if let session = windowSession {
          session.selectContext(section: .writing, draftID: peer.id) { section, selectedID in
            store.selectSection(section)
            store.selectDraft(selectedID)
          }
        } else {
          _ = store.focusDraft(peer.id, section: .writing)
        }
      }
      .buttonStyle(.borderless)
      .controlSize(.small)
      .accessibilityIdentifier("translation-open-direct-\(peer.id.uuidString)")

      Button("并排对照") {
        if let session = windowSession {
          session.openDraftInSplitComparison(peer.id, pinPrimary: true) { section, activeID in
            store.selectSection(section)
            _ = store.activateDraftSelectionContext(activeID)
          }
        } else {
          _ = store.focusDraft(peer.id, section: .writing)
        }
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .accessibilityLabel(String(localized: "在右侧并排对照此译文"))
      .accessibilityIdentifier("translation-open-split-\(peer.id.uuidString)")
    }
  }
}

private struct TranslationCreationSheet: View {
  let sourceDraftID: UUID
  @ObservedObject var store: WorkbenchStore
  let onCreated: (UUID) -> Void
  let onCreatedForSplitComparison: ((UUID) -> Void)?
  @ObservedObject private var ai: WorkbenchAIFeatureFacade
  @State private var languageCode = "en"
  @State private var preview: AITranslationDraftPlan?
  @State private var previewIssue: String?
  @State private var plan: AITranslationDraftPlan?
  @State private var message: String?
  @State private var generationTask: Task<Void, Never>?
  @State private var ownerToken: UUID?
  @State private var didCopyPath = false
  @State private var didCopyMarkdown = false
  @Environment(\.dismiss) private var dismiss

  init(
    sourceDraftID: UUID,
    store: WorkbenchStore,
    onCreated: @escaping (UUID) -> Void,
    onCreatedForSplitComparison: ((UUID) -> Void)? = nil
  ) {
    self.sourceDraftID = sourceDraftID
    self.store = store
    self.onCreated = onCreated
    self.onCreatedForSplitComparison = onCreatedForSplitComparison
    _ai = ObservedObject(wrappedValue: store.ai)
  }

  private var source: ArticleDraft? {
    store.drafts.first { $0.id == sourceDraftID }
  }

  private var target: AIPublishingChatTranslationTarget {
    AIPublishingChatTranslationDraftService.supportedTargets.first {
      $0.languageCode == languageCode
    } ?? AIPublishingChatTranslationDraftService.supportedTargets[0]
  }

  private var displayedPlan: AITranslationDraftPlan? { plan ?? preview }
  private var issue: String? {
    displayedPlan.flatMap { ai.translationCreationIssue(for: $0) } ?? previewIssue
  }
  private var isGenerating: Bool { ownerToken != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      Text("创建译文版本")
        .font(.workbenchTitle2.weight(.semibold))
      Text("选择目标语言，生成后审阅标题、摘要与全文，再确认创建新草稿。")
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)

      Picker("目标语言", selection: $languageCode) {
        ForEach(AIPublishingChatTranslationDraftService.supportedTargets, id: \.languageCode) {
          target in
          Text(target.workbenchLocalizedDisplayName).tag(target.languageCode)
        }
      }
      .disabled(isGenerating)
      .accessibilityLabel("译文目标语言")
      .accessibilityIdentifier("translation-target-language")
      .onChange(of: languageCode) { _, _ in
        plan = nil
        message = nil
        refreshPreview()
      }

      if let source, let displayedPlan {
        let destinationPath = store.profile(for: source).markdownPath(
          for: displayedPlan.translatedDraft)
        VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
          HStack(spacing: WorkbenchSpacing.control) {
            Text("目标路径")
              .font(.workbenchHeadline)
            Spacer()
            Button {
              ClipboardWriter.copy(
                destinationPath,
                successMessage: String(localized: "已复制译文路径。")
              ) { _ in
                didCopyPath = true
              }
            } label: {
              Label(
                didCopyPath ? "已复制路径" : "复制路径",
                systemImage: didCopyPath ? "checkmark" : "doc.on.doc"
              )
              .font(.workbenchMetadata)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("translation-copy-destination-path")
          }
          Text(destinationPath)
            .font(.workbenchMetadata.monospaced())
            .textSelection(.enabled)
            .accessibilityLabel("译文目标路径")
            .accessibilityIdentifier("translation-destination-path")
          if plan == nil {
            Text("生成后会再次显示最终路径；译文默认保持草稿状态。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
          if store.profile(for: source).siteKind == .hugo, source.translationKey == nil {
            Text("确认创建时会为原稿和译文保存相同的 Hugo 翻译关联键。")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
        }
      }

      if let issue {
        Label(issue, systemImage: "exclamationmark.triangle")
          .foregroundStyle(WorkbenchTheme.warning)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("translation-creation-conflict")
      }
      if let message {
        Text(message)
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let plan {
        translationReview(plan.translatedDraft)
      } else if isGenerating {
        ProgressView("正在生成译文计划…")
          .accessibilityLabel("正在生成译文计划")
      } else {
        Text("全文会按当前 AI 配置发送，沿用已有的数据发送授权。取消不会创建文章。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      HStack(spacing: WorkbenchSpacing.control) {
        Button("取消") {
          cancelGeneration()
          dismiss()
        }
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("取消创建译文")
        Spacer()
        if plan != nil {
          Button("重新生成") { generate() }
            .disabled(isGenerating || ai.isChatRunning || issue != nil)
            .accessibilityLabel("重新生成译文计划")
        } else {
          Button("生成翻译计划") { generate() }
            .disabled(source == nil || preview == nil || issue != nil || ai.isChatRunning)
            .accessibilityLabel("生成翻译计划")
            .accessibilityIdentifier("generate-translation-plan")
        }
        if let plan {
          if let onCreatedForSplitComparison {
            Button("创建并左右对照") {
              if let created = ai.createLinkedTranslationDraft(from: plan) {
                onCreatedForSplitComparison(created.id)
                dismiss()
              } else {
                message = ai.chatMessage
              }
            }
            .buttonStyle(.bordered)
            .disabled(isGenerating || issue != nil)
            .accessibilityLabel("创建译文草稿并在右侧并排对照")
            .accessibilityIdentifier("confirm-translation-split-open")
          }
          Button("确认创建并打开") {
            if let created = ai.createLinkedTranslationDraft(from: plan) {
              onCreated(created.id)
              dismiss()
            } else {
              message = ai.chatMessage
            }
          }
          .workbenchProminentActionStyle()
          .disabled(isGenerating || issue != nil)
          .keyboardShortcut(.defaultAction)
          .accessibilityLabel("确认创建并打开译文草稿")
          .accessibilityIdentifier("confirm-translation-creation")
        }
      }
    }
    .padding(WorkbenchSpacing.page)
    .frame(minWidth: 480, idealWidth: 620, maxWidth: 760, minHeight: 320, maxHeight: 760)
    .onExitCommand {
      cancelGeneration()
      dismiss()
    }
    .accessibilityElement(children: .contain)
    .onAppear(perform: refreshPreview)
    .onChange(of: source) { _, _ in refreshPreview() }
    .onDisappear(perform: cancelGeneration)
  }

  private func refreshPreview() {
    preview = nil
    previewIssue = nil
    guard let source else {
      previewIssue = String(localized: "找不到翻译计划对应的原稿。")
      return
    }
    do {
      preview = try ai.translationCreationPreview(source: source, target: target)
    } catch {
      previewIssue = error.localizedDescription
    }
  }

  private func translationReview(_ translated: ArticleDraft) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
        HStack(spacing: WorkbenchSpacing.control) {
          Text(translated.title)
            .font(.workbenchHeadline)
            .accessibilityLabel("译文标题")
          Spacer()
          let charCountText = translated.bodyMarkdown.count.formatted()
          Text("\(charCountText) 字")
            .font(.workbenchMetadata.monospacedDigit())
            .foregroundStyle(.workbenchSecondary)
          Button {
            ClipboardWriter.copy(
              translated.bodyMarkdown,
              successMessage: String(localized: "已复制译文正文。")
            ) { _ in
              didCopyMarkdown = true
            }
          } label: {
            Label(
              didCopyMarkdown ? "已复制译文" : "复制译文正文",
              systemImage: didCopyMarkdown ? "checkmark" : "doc.on.doc"
            )
            .font(.workbenchMetadata)
          }
          .buttonStyle(.borderless)
          .accessibilityIdentifier("translation-copy-body-markdown")
        }
        if !translated.summary.isEmpty {
          Text(translated.summary)
            .foregroundStyle(.workbenchSecondary)
            .accessibilityLabel("译文摘要")
        }
        Text(translated.bodyMarkdown)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityLabel("译文全文预览")
      }
      .textSelection(.enabled)
      .padding(WorkbenchSpacing.card)
    }
    .frame(minHeight: 160, idealHeight: 320, maxHeight: 420)
    .background(
      Color.primary.opacity(0.035),
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
    )
  }

  private func generate() {
    guard !isGenerating else { return }
    let token = UUID()
    let selectedTarget = target
    plan = nil
    message = nil
    ownerToken = token
    generationTask = Task { @MainActor in
      let result = await ai.generateTranslationDraftPlan(
        sourceDraftID: sourceDraftID, target: selectedTarget, ownerToken: token)
      guard !Task.isCancelled, ownerToken == token else { return }
      plan = result
      if result == nil {
        message = ai.chatMessage ?? String(localized: "未能生成译文计划，请检查 AI 配置后重试。")
      }
      ownerToken = nil
      generationTask = nil
    }
  }

  private func cancelGeneration() {
    generationTask?.cancel()
    generationTask = nil
    if let ownerToken {
      ai.cancelChatReply(expectedOwnerToken: ownerToken)
    }
    ownerToken = nil
  }
}
