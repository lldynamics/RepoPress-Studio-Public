import AppKit
import PublishingDomainContracts
import PublishingMarkdownCore
import SwiftUI
import WebKit

private final class MarkdownSplitPreviewScriptProxy: NSObject, WKScriptMessageHandler {
  weak var controller: MarkdownSplitPreviewController?

  init(controller: MarkdownSplitPreviewController) {
    self.controller = controller
  }

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    let name = message.name
    let body = message.body
    MainActor.assumeIsolated {
      controller?.handleScriptMessage(name: name, body: body)
    }
  }
}

struct MarkdownSplitPreviewHostView: NSViewRepresentable {
  final class Coordinator {
    weak var controller: MarkdownSplitPreviewController?
  }

  let controller: MarkdownSplitPreviewController
  let draftID: UUID
  let title: String
  let bodyMarkdown: String
  let theme: MarkdownSplitPreviewTheme
  let attachments: [DraftAttachment]

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> WKWebView {
    context.coordinator.controller = controller
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    let proxy = MarkdownSplitPreviewScriptProxy(controller: controller)
    configuration.userContentController.add(
      proxy,
      name: MarkdownSplitPreviewController.scrollMessageHandlerName
    )
    configuration.userContentController.add(
      proxy,
      name: MarkdownSplitPreviewController.lineJumpMessageHandlerName
    )
    configuration.userContentController.add(
      proxy,
      name: MarkdownSplitPreviewController.copyCodeMessageHandlerName
    )
    MarkdownSplitPreviewController.installContentRuleListIfAvailable(
      on: configuration.userContentController
    )
    let webView = WKWebView(frame: .zero, configuration: configuration)
    webView.setValue(false, forKey: "drawsBackground")
    controller.attach(webView)
    controller.scheduleRender(
      draftID: draftID,
      title: title,
      bodyMarkdown: bodyMarkdown,
      theme: theme,
      attachments: attachments,
      debounceMilliseconds: 0
    )
    return webView
  }

  func updateNSView(_ nsView: WKWebView, context: Context) {
    context.coordinator.controller = controller
    controller.attach(nsView)
    controller.scheduleRender(
      draftID: draftID,
      title: title,
      bodyMarkdown: bodyMarkdown,
      theme: theme,
      attachments: attachments
    )
  }

  static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
    coordinator.controller?.detach(nsView)
    nsView.configuration.userContentController.removeScriptMessageHandler(
      forName: MarkdownSplitPreviewController.scrollMessageHandlerName
    )
    nsView.configuration.userContentController.removeScriptMessageHandler(
      forName: MarkdownSplitPreviewController.lineJumpMessageHandlerName
    )
    nsView.configuration.userContentController.removeScriptMessageHandler(
      forName: MarkdownSplitPreviewController.copyCodeMessageHandlerName
    )
  }
}

struct MarkdownSplitPreviewPane: View {
  let controller: MarkdownSplitPreviewController
  let draftID: UUID
  let title: String
  let bodyMarkdown: String
  let theme: MarkdownSplitPreviewTheme
  let attachments: [DraftAttachment]
  @Binding var isScrollSyncEnabled: Bool
  let onClose: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      headerBar
      Divider()
      MarkdownSplitPreviewHostView(
        controller: controller,
        draftID: draftID,
        title: title,
        bodyMarkdown: bodyMarkdown,
        theme: theme,
        attachments: attachments
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(WorkbenchWritingSurface.color(usesWarmPaper: theme.usesWarmPaper))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(String(localized: "实时排版预览"))
    .accessibilityIdentifier("markdown-split-preview-pane")
  }

  private var headerBar: some View {
    HStack(spacing: WorkbenchSpacing.icon) {
      Label("实时预览", systemImage: "rectangle.split.2x1")
        .font(.workbenchMetadata.weight(.semibold))
        .foregroundStyle(.workbenchSecondary)
        .lineLimit(1)

      Spacer(minLength: WorkbenchSpacing.tight)

      Button {
        isScrollSyncEnabled.toggle()
      } label: {
        Image(
          systemName: isScrollSyncEnabled
            ? "arrow.up.and.down.circle.fill" : "arrow.up.and.down.circle"
        )
        .font(.workbenchMetadata.weight(.medium))
        .frame(width: WorkbenchIconSize.section, height: WorkbenchIconSize.section)
        .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .foregroundStyle(isScrollSyncEnabled ? WorkbenchTheme.primary : WorkbenchTheme.secondaryText)
      .help(
        isScrollSyncEnabled
          ? String(localized: "已开启双向同步滚动；双击预览段落可定位源码")
          : String(localized: "开启编辑器与预览的双向同步滚动")
      )
      .accessibilityLabel(String(localized: "同步滚动"))
      .accessibilityValue(
        isScrollSyncEnabled ? String(localized: "已开启") : String(localized: "已关闭")
      )
      .accessibilityIdentifier("markdown-split-preview-sync-toggle")

      Button(action: onClose) {
        Image(systemName: "xmark")
          .font(.workbenchMetadata.weight(.semibold))
          .frame(width: WorkbenchIconSize.section, height: WorkbenchIconSize.section)
          .contentShape(Rectangle())
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .foregroundStyle(.workbenchSecondary)
      .help(String(localized: "关闭分栏预览（⌃⌘P）"))
      .accessibilityLabel(String(localized: "关闭分栏预览"))
      .accessibilityIdentifier("markdown-split-preview-close")
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, 2)
    .background(WorkbenchSurface.inspector.opacity(0.6))
  }
}

/// Keeps the editor in a single fixed structural slot so toggling Split Preview
/// never recreates the AppKit NSTextView, selection, IME state, or undo stack.
struct MarkdownSplitPreviewDockSurface<Editor: View, Preview: View>: View {
  let isPresented: Bool
  @AppStorage("workspace.markdownSplitPreviewFraction")
  private var preferredFraction = MarkdownSplitPreviewPresentationPolicy.defaultFraction
  @State private var dragStartFraction: Double?
  @ViewBuilder let editor: () -> Editor
  @ViewBuilder let preview: () -> Preview

  var body: some View {
    GeometryReader { geometry in
      let availableWidth = geometry.size.width
      let usesDocked = MarkdownSplitPreviewPresentationPolicy.usesDockedSplit(
        isPresented: isPresented,
        availableWidth: availableWidth
      )
      let previewWidth = MarkdownSplitPreviewPresentationPolicy.previewWidth(
        availableWidth: availableWidth,
        preferredFraction: preferredFraction
      )

      VStack(spacing: 0) {
        HStack(spacing: 0) {
          editor()
            .frame(maxWidth: .infinity, maxHeight: .infinity)

          if usesDocked {
            splitResizeHandle(availableWidth: availableWidth)
            preview()
              .frame(width: previewWidth)
              .frame(maxHeight: .infinity)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        if isPresented && !usesDocked {
          Divider()
          preview()
            .frame(maxWidth: .infinity)
            .frame(height: max(180, geometry.size.height * 0.45))
        }
      }
    }
  }

  private func splitResizeHandle(availableWidth: CGFloat) -> some View {
    ZStack {
      Rectangle()
        .fill(Color(nsColor: .separatorColor))
        .frame(width: 1)
      Color.clear
        .frame(width: WorkbenchSpacing.control)
        .contentShape(Rectangle())
    }
    .frame(width: WorkbenchSpacing.control)
    .frame(maxHeight: .infinity)
    .gesture(
      DragGesture(minimumDistance: 1)
        .onChanged { value in
          let base =
            dragStartFraction
            ?? MarkdownSplitPreviewPresentationPolicy.clampedFraction(preferredFraction)
          if dragStartFraction == nil {
            dragStartFraction = base
          }
          guard availableWidth > 1 else { return }
          let deltaFraction = Double(-value.translation.width / availableWidth)
          preferredFraction = MarkdownSplitPreviewPresentationPolicy.clampedFraction(
            base + deltaFraction
          )
        }
        .onEnded { _ in
          dragStartFraction = nil
        }
    )
    .accessibilityElement()
    .accessibilityLabel(String(localized: "调整预览分栏宽度"))
    .accessibilityValue(
      String(
        format: String(localized: "预览占 %lld%%"),
        Int64(
          (MarkdownSplitPreviewPresentationPolicy.clampedFraction(preferredFraction) * 100)
            .rounded())
      )
    )
    .accessibilityAdjustableAction { direction in
      let step = direction == .increment ? 0.05 : -0.05
      preferredFraction = MarkdownSplitPreviewPresentationPolicy.clampedFraction(
        preferredFraction + step
      )
    }
    .accessibilityIdentifier("markdown-split-preview-divider")
  }
}
