import SwiftUI

/// Presentation preferences live with the dock rather than the document editor.
struct MarkdownOutlineDockSurface<Editor: View, Outline: View>: View {
  let isPresented: Bool
  let onClose: () -> Void
  @ViewBuilder let editor: () -> Editor
  @ViewBuilder let outline:
    (CGFloat, MarkdownOutlineDockSide, @escaping (MarkdownOutlineDockSide) -> Void) -> Outline
  @AppStorage("workspace.markdownOutlineDockSide") private var sideRawValue =
    MarkdownOutlineDockSide.right.rawValue
  @AppStorage("workspace.markdownOutlineDockWidth") private var preferredWidth =
    Double(MarkdownOutlinePresentationPolicy.defaultDockWidth)
  @State private var isCompactExpanded = false

  var body: some View {
    MarkdownOutlineDockLayout(
      isPresented: isPresented,
      side: MarkdownOutlineDockSide(rawValue: sideRawValue) ?? .right,
      preferredWidth: $preferredWidth,
      isCompactExpanded: $isCompactExpanded,
      onClose: onClose,
      editor: editor,
      outline: { width in
        outline(width, MarkdownOutlineDockSide(rawValue: sideRawValue) ?? .right) {
          sideRawValue = $0.rawValue
        }
      })
  }
}

/// The editor stays in one structural slot while the outline changes sides or
/// collapses. This preserves its native text view, selection and undo owner.
struct MarkdownOutlineDockLayout<Editor: View, Outline: View>: View {
  let isPresented: Bool
  let side: MarkdownOutlineDockSide
  @Binding var preferredWidth: Double
  let onClose: () -> Void
  let editor: Editor
  let outline: (CGFloat) -> Outline
  @Binding var isCompactExpanded: Bool
  @GestureState private var outlineTranslation: CGFloat = 0

  init(
    isPresented: Bool,
    side: MarkdownOutlineDockSide,
    preferredWidth: Binding<Double>,
    isCompactExpanded: Binding<Bool>,
    onClose: @escaping () -> Void,
    @ViewBuilder editor: () -> Editor,
    @ViewBuilder outline: @escaping (CGFloat) -> Outline
  ) {
    self.isPresented = isPresented
    self.side = side
    self._preferredWidth = preferredWidth
    self._isCompactExpanded = isCompactExpanded
    self.onClose = onClose
    self.editor = editor()
    self.outline = outline
  }

  var body: some View {
    GeometryReader { geometry in
      let isDocked = MarkdownOutlinePresentationPolicy.usesDockedLayout(
        isPresented: isPresented, availableWidth: geometry.size.width)
      let availableWidth = geometry.size.width
      let resize = WorkbenchPaneResize(
        preferred: CGFloat(preferredWidth), trailing: side == .right
      ) {
        MarkdownOutlinePresentationPolicy.dockedWidth(
          availableWidth: availableWidth, preferredWidth: $0)
      }
      let width = resize.width(translation: outlineTranslation)

      VStack(spacing: 0) {
        if isPresented && !isDocked {
          compactHeader
          if isCompactExpanded {
            outline(max(0, geometry.size.width))
              .frame(height: min(300, max(0, geometry.size.height * 0.45)))
              .clipped()
              .accessibilityIdentifier("markdown-outline-compact-content")
            Divider()
          }
        }

        HStack(spacing: 0) {
          if isDocked && side == .left {
            dockedOutline(width: width)
            resizeHandle(resize, width: width)
          }

          editor
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("markdown-outline-editor-area")

          if isDocked && side == .right {
            resizeHandle(resize, width: width)
            dockedOutline(width: width)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .onChange(of: isDocked) { _, _ in isCompactExpanded = false }
      .onChange(of: isPresented) { _, isPresented in
        if !isPresented { isCompactExpanded = false }
      }
    }
  }

  private var compactHeader: some View {
    HStack {
      Button {
        isCompactExpanded.toggle()
      } label: {
        Label("文章大纲", systemImage: isCompactExpanded ? "chevron.down" : "chevron.right")
      }
      .buttonStyle(.borderless)
      .help(isCompactExpanded ? String(localized: "收起文章大纲") : String(localized: "展开文章大纲"))
      .accessibilityValue(isCompactExpanded ? Text("已展开") : Text("已收起"))
      .accessibilityIdentifier("markdown-outline-compact-toggle")

      Spacer(minLength: 0)

      Button(action: onClose) {
        Image(systemName: "xmark")
      }
      .buttonStyle(.borderless)
      .help(String(localized: "关闭文章大纲"))
      .accessibilityLabel("关闭文章大纲")
    }
    .padding(.horizontal, WorkbenchSpacing.content)
    .padding(.vertical, WorkbenchSpacing.control)
    .accessibilityIdentifier("markdown-outline-compact-bar")
  }

  private func dockedOutline(width: CGFloat) -> some View {
    outline(width)
      .frame(width: width)
      .frame(maxHeight: .infinity)
      .clipped()
      .accessibilityIdentifier("markdown-outline-dock")
  }

  private func resizeHandle(_ resize: WorkbenchPaneResize, width: CGFloat) -> some View {
    WorkbenchPaneDivider(
      resize: resize, translation: $outlineTranslation, step: 16,
      handleWidth: MarkdownOutlinePresentationPolicy.resizeHandleWidth
    ) { preferredWidth = Double($0) }
    .help(String(localized: "拖动调整大纲宽度"))
    .accessibilityLabel("调整大纲宽度")
    .accessibilityValue(Text(width, format: .number.precision(.fractionLength(0))))
    .accessibilityIdentifier("markdown-outline-resize-handle")
  }
}
