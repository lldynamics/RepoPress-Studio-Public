import SwiftUI

struct ReaderContextualActionOutcome: Equatable {
  let feedbackMessage: String?
  let isFailure: Bool

  static let silent = Self(feedbackMessage: nil, isFailure: false)

  static func success(_ message: String) -> Self {
    Self(feedbackMessage: message, isFailure: false)
  }

  static func failure(_ message: String) -> Self {
    Self(feedbackMessage: message, isFailure: true)
  }
}

enum RSSContextualExplainPromptBuilder {
  static func prompt(selectedText: String, articleTitle: String?) -> String? {
    let normalizedSelection = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedSelection.isEmpty else { return nil }
    let quoted =
      normalizedSelection
      .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map { "> \($0)" }
      .joined(separator: "\n")
    let trimmedTitle = articleTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if trimmedTitle.isEmpty {
      return "\(String(localized: "请解释以下选中内容："))\n\n\(quoted)"
    }
    let header = String(
      format: String(localized: "请解释以下内容（来自《%@》）："),
      trimmedTitle
    )
    return "\(header)\n\n\(quoted)"
  }
}

enum RSSContextualTranslatePromptBuilder {
  static func prompt(selectedText: String, articleTitle: String?) -> String? {
    let normalizedSelection = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalizedSelection.isEmpty else { return nil }
    let quoted =
      normalizedSelection
      .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map { "> \($0)" }
      .joined(separator: "\n")
    let trimmedTitle = articleTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if trimmedTitle.isEmpty {
      return "\(String(localized: "请翻译以下选中内容："))\n\n\(quoted)"
    }
    let header = String(
      format: String(localized: "请翻译以下内容（来自《%@》）："),
      trimmedTitle
    )
    return "\(header)\n\n\(quoted)"
  }
}

enum RSSArticleReaderExplainPolicy {
  struct ExecutionResult: Equatable {
    let outcome: ReaderContextualActionOutcome
    let announcement: String
  }

  @MainActor
  static func explainAndAnnounce(
    selectedText: String,
    articleTitle: String?,
    commandAction: AIChatWorkspaceCommandAction?
  ) -> ReaderContextualActionOutcome {
    let result = execute(
      selectedText: selectedText,
      articleTitle: articleTitle,
      commandAction: commandAction
    )
    EditorAccessibilityAnnouncementCenter.announce(result.announcement)
    return result.outcome
  }

  @MainActor
  static func translateAndAnnounce(
    selectedText: String,
    articleTitle: String?,
    commandAction: AIChatWorkspaceCommandAction?
  ) -> ReaderContextualActionOutcome {
    let result = executeTranslation(
      selectedText: selectedText,
      articleTitle: articleTitle,
      commandAction: commandAction
    )
    EditorAccessibilityAnnouncementCenter.announce(result.announcement)
    return result.outcome
  }

  @MainActor
  static func executeTranslation(
    selectedText: String,
    articleTitle: String?,
    commandAction: AIChatWorkspaceCommandAction?
  ) -> ExecutionResult {
    guard let commandAction else {
      let message = String(localized: "当前窗口无法打开 AI 助手")
      return ExecutionResult(outcome: .failure(message), announcement: message)
    }
    guard commandAction.isAvailable else {
      let message =
        commandAction.unavailableReason ?? String(localized: "扩大窗口后可使用详情栏")
      return ExecutionResult(outcome: .failure(message), announcement: message)
    }
    guard
      let prompt = RSSContextualTranslatePromptBuilder.prompt(
        selectedText: selectedText,
        articleTitle: articleTitle
      ),
      commandAction.openGeneralPrompt?(prompt) == true
    else {
      let message = String(localized: "未能打开 AI 助手")
      return ExecutionResult(outcome: .failure(message), announcement: message)
    }
    return ExecutionResult(
      outcome: .success(String(localized: "已填入 AI 助手")),
      announcement: String(
        format: String(localized: "已在 AI 助手中准备翻译：%@"),
        String(selectedText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
      )
    )
  }

  @MainActor
  static func execute(
    selectedText: String,
    articleTitle: String?,
    commandAction: AIChatWorkspaceCommandAction?
  ) -> ExecutionResult {
    guard let commandAction else {
      let message = String(localized: "当前窗口无法打开 AI 助手")
      return ExecutionResult(outcome: .failure(message), announcement: message)
    }
    guard commandAction.isAvailable else {
      let message =
        commandAction.unavailableReason ?? String(localized: "扩大窗口后可使用详情栏")
      return ExecutionResult(outcome: .failure(message), announcement: message)
    }
    guard
      let prompt = RSSContextualExplainPromptBuilder.prompt(
        selectedText: selectedText,
        articleTitle: articleTitle
      ),
      commandAction.openGeneralPrompt?(prompt) == true
    else {
      let message = String(localized: "未能打开 AI 助手")
      return ExecutionResult(outcome: .failure(message), announcement: message)
    }
    return ExecutionResult(
      outcome: .success(String(localized: "已填入 AI 助手")),
      announcement: String(
        format: String(localized: "已在 AI 助手中准备解释：%@"),
        String(selectedText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20))
      )
    )
  }

  @MainActor
  static func quoteToDraft(
    workflowIsBusy: Bool,
    startDerivation: () -> Void
  ) -> ReaderContextualActionOutcome {
    guard !workflowIsBusy else {
      let message = String(localized: "正在处理另一项 RSS 操作，请稍候。")
      EditorAccessibilityAnnouncementCenter.announce(message)
      return .failure(message)
    }
    startDerivation()
    return .success(String(localized: "正在转引草稿…"))
  }
}

struct ReaderContextualSelectionBar: View {
  let selectedText: String
  let onExplain: (String) -> ReaderContextualActionOutcome
  let onTranslate: (String) -> ReaderContextualActionOutcome
  let onHighlight: (String) -> ReaderContextualActionOutcome
  let onQuoteToDraft: (String) -> ReaderContextualActionOutcome
  let onSpeak: (String) -> Void
  @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
  @State private var feedback: ReaderContextualActionOutcome? = nil
  @State private var feedbackTask: Task<Void, Never>? = nil

  var body: some View {
    actionBar
      .overlay {
        feedbackOverlay
          .animation(
            WorkbenchMotion.animation(
              for: .statusChange,
              reduceMotion: accessibilityReduceMotion
            ),
            value: feedback
          )
      }
      .font(.workbenchMetadata.weight(.medium))
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.icon)
      .workbenchGlassSurface(
        material: .regularMaterial,
        in: Capsule()
      )
      .shadow(color: .black.opacity(0.18), radius: 8, x: 0, y: 4)
      .onDisappear {
        feedbackTask?.cancel()
        feedbackTask = nil
      }
  }

  private var actionBar: some View {
    HStack(spacing: 6) {
      Button {
        showFeedback(onExplain(selectedText))
      } label: {
        Label(String(localized: "解释"), systemImage: "lightbulb")
      }
      .help(String(localized: "AI 解释专业术语/概念"))

      Divider()
        .frame(height: 14)

      Button {
        showFeedback(onTranslate(selectedText))
      } label: {
        Label(String(localized: "翻译"), systemImage: "translate")
      }
      .help(String(localized: "AI 翻译选中文本"))

      Divider()
        .frame(height: 14)

      Button {
        showFeedback(onHighlight(selectedText))
      } label: {
        Label(String(localized: "高亮"), systemImage: "highlighter")
      }
      .help(String(localized: "添加划线与标注笔记"))

      Divider()
        .frame(height: 14)

      Button {
        showFeedback(onQuoteToDraft(selectedText))
      } label: {
        Label(String(localized: "转引草稿"), systemImage: "square.and.pencil")
      }
      .help(String(localized: "引用选中文本创建新博客草稿"))

      Divider()
        .frame(height: 14)

      Button {
        onSpeak(selectedText)
      } label: {
        Label(String(localized: "朗读"), systemImage: "speaker.wave.2")
      }
      .help(String(localized: "语音朗读选中内容"))
    }
    .opacity(feedback == nil ? 1 : 0)
    .allowsHitTesting(feedback == nil)
    .accessibilityHidden(feedback != nil)
  }

  @ViewBuilder
  private var feedbackOverlay: some View {
    if let feedback, let message = feedback.feedbackMessage {
      Label(
        message,
        systemImage: feedback.isFailure
          ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
      )
      .font(.workbenchMetadata.weight(.semibold))
      .foregroundStyle(feedback.isFailure ? WorkbenchTheme.warning : WorkbenchTheme.success)
      .padding(.horizontal, WorkbenchSpacing.tight)
      .transition(
        WorkbenchMotion.statusTransition(reduceMotion: accessibilityReduceMotion)
      )
    }
  }

  private func showFeedback(_ outcome: ReaderContextualActionOutcome) {
    guard outcome.feedbackMessage != nil else { return }
    feedbackTask?.cancel()
    feedback = outcome
    let delayNanoseconds: UInt64 = outcome.isFailure ? 2_200_000_000 : 1_200_000_000
    feedbackTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: delayNanoseconds)
      guard !Task.isCancelled else { return }
      feedback = nil
      feedbackTask = nil
    }
  }
}
