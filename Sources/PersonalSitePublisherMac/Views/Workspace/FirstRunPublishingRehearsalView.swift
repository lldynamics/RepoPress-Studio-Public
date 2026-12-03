import SwiftUI
import WebKit

struct FirstRunPublishingRehearsalView: View {
  private enum Step {
    case writing
    case preview
    case review(FirstRunPublishingRehearsal.Review)
    case finished(FirstRunPublishingRehearsal.Receipt)

    var title: LocalizedStringKey {
      switch self {
      case .writing: "编辑示例文章"
      case .preview: "查看示例主题预览"
      case .review: "核对 Git 改动"
      case .finished: "发布演练完成"
      }
    }
  }

  let close: () -> Void
  @State private var step = Step.writing
  @State private var markdown = FirstRunPublishingRehearsal.startingMarkdown
  @State private var operation: Task<Void, Never>?
  @State private var error: String?
  @State private var isConfirming = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 6) {
        Text(step.title).font(.workbenchTitle3.weight(.semibold))
        Text("演练使用临时示例仓库。提交只在本机完成，退出后清除示例内容。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      }
      .padding(WorkbenchSpacing.spacious)
      Divider()
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(WorkbenchSpacing.content)
      if let error {
        AccessibleStatusMessage(message: error, severity: .error)
          .padding(.horizontal, WorkbenchSpacing.content)
          .padding(.bottom, WorkbenchSpacing.content)
      }
      Divider()
      footer.padding(WorkbenchSpacing.content)
    }
    .onDisappear { operation?.cancel() }
  }

  @ViewBuilder
  private var content: some View {
    switch step {
    case .writing:
      TextEditor(text: $markdown)
        .font(.workbenchBody.monospaced())
        .accessibilityLabel("示例文章 Markdown 正文")
        .accessibilityIdentifier("first-publish-rehearsal-editor")
    case .preview:
      FirstRunRehearsalPreview(html: FirstRunPublishingRehearsal.previewHTML(markdown: markdown))
        .accessibilityLabel("示例主题预览")
    case .review(let review):
      VStack(alignment: .leading, spacing: 8) {
        Text(verbatim: review.filePath).font(.workbenchBody.monospaced())
        ScrollView([.vertical, .horizontal]) {
          Text(verbatim: review.diff)
            .font(.workbenchMetadata.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityLabel("将要提交的文件差异")
        .accessibilityIdentifier("first-publish-rehearsal-diff")
      }
    case .finished(let receipt):
      VStack(alignment: .leading, spacing: 12) {
        Label("已在示例仓库完成本地提交", systemImage: "checkmark.circle.fill")
          .font(.workbenchHeadline)
          .accessibilityIdentifier("first-publish-rehearsal-complete")
        Text("模拟提交：\(receipt.commit)")
          .font(.workbenchBody.monospaced())
          .textSelection(.enabled)
        Text("返回后可连接自己的仓库，按相同步骤审阅并发布文章。")
          .foregroundStyle(.workbenchSecondary)
      }
    }
  }

  private var footer: some View {
    HStack {
      Button("返回开始方式", action: close)
        .keyboardShortcut(.cancelAction)
      Spacer()
      if operation != nil {
        ProgressView().controlSize(.small).accessibilityLabel("正在处理示例仓库")
      }
      switch step {
      case .writing:
        Button("预览文章") { go(.preview) }
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .disabled(!FirstRunPublishingRehearsal.canReview(markdown))
      case .preview:
        Button("返回修改") { go(.writing) }.disabled(operation != nil)
        Button("审阅 Git 改动", action: prepareReview)
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .disabled(operation != nil)
      case .review(let review):
        Button("上一步") { go(.preview) }.disabled(operation != nil)
        Button("模拟发布") { isConfirming = true }
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .disabled(operation != nil)
          .confirmationDialog("提交上述示例改动？", isPresented: $isConfirming) {
            Button("确认本地提交") { confirm(review) }
            Button("取消", role: .cancel) {}
          } message: {
            Text("此次操作只会在临时示例仓库创建 Git 提交。")
          }
      case .finished:
        Button("完成", action: close)
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
      }
    }
  }

  private func go(_ next: Step) {
    error = nil
    step = next
  }

  private func prepareReview() {
    let source = markdown
    run { .review(try await FirstRunPublishingRehearsal().prepare(markdown: source)) }
  }

  private func confirm(_ review: FirstRunPublishingRehearsal.Review) {
    run { .finished(try await FirstRunPublishingRehearsal().confirm(review)) }
  }

  private func run(_ work: @escaping @MainActor () async throws -> Step) {
    guard operation == nil else { return }
    error = nil
    operation = Task { @MainActor in
      defer { operation = nil }
      do {
        let next = try await work()
        if !Task.isCancelled { go(next) }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}

private struct FirstRunRehearsalPreview: NSViewRepresentable {
  final class Coordinator: NSObject, WKNavigationDelegate {
    var html: String?

    func webView(
      _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
      decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
      let isLoadedDocument =
        navigationAction.navigationType == .other
        && navigationAction.request.url?.absoluteString == "about:blank"
      decisionHandler(isLoadedDocument ? .allow : .cancel)
    }
  }

  let html: String

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    let webView = WKWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = context.coordinator
    return webView
  }

  func updateNSView(_ webView: WKWebView, context: Context) {
    guard context.coordinator.html != html else { return }
    context.coordinator.html = html
    webView.loadHTMLString(html, baseURL: nil)
  }
}
