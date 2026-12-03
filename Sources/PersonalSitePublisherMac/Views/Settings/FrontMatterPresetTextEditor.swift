import AppKit
import SwiftUI

/// Settings replacements are separate from typing undo. Each editor owns its
/// undo manager so an old text edit cannot target a newly installed preset.
struct FrontMatterPresetTextEditor: NSViewRepresentable {
  @Binding var text: String

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSScrollView()
    scrollView.hasVerticalScroller = true
    scrollView.drawsBackground = false
    let textView = FrontMatterPresetTextView(frame: .zero)
    textView.isRichText = false
    textView.allowsUndo = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.applyTextScale(WorkbenchTextScale.current)
    textView.textContainerInset = NSSize(width: 6, height: 6)
    textView.drawsBackground = false
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainer?.widthTracksTextView = true
    textView.setAccessibilityLabel(String(localized: "自定义 Front-matter 预设字段"))
    textView.setAccessibilityHelp(
      String(localized: "按 Control-Tab 移到下一个控件；按 Control-Shift-Tab 移到上一个控件。"))
    textView.setAccessibilityIdentifier("settings-global-front-matter-preset-editor")
    textView.installPreset(text)
    textView.delegate = context.coordinator
    scrollView.documentView = textView
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    context.coordinator.parent = self
    guard let textView = scrollView.documentView as? FrontMatterPresetTextView else { return }
    guard !textView.hasMarkedText() else { return }
    textView.applyTextScale(WorkbenchTextScale.current)
    if textView.string != text { textView.installPreset(text) }
  }

  func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

  @MainActor
  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: FrontMatterPresetTextEditor
    init(parent: FrontMatterPresetTextEditor) { self.parent = parent }

    func textDidChange(_ notification: Notification) {
      guard let textView = notification.object as? NSTextView, !textView.hasMarkedText() else {
        return
      }
      parent.text = textView.string
    }
  }
}

@MainActor
final class FrontMatterPresetTextView: NSTextView {
  private let presetUndoManager = UndoManager()
  override var undoManager: UndoManager? { presetUndoManager }

  func applyTextScale(_ scale: CGFloat) {
    font = .monospacedSystemFont(ofSize: (11 * scale).rounded(), weight: .regular)
  }

  override func keyDown(with event: NSEvent) {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if !hasMarkedText(), event.keyCode == 48, modifiers.contains(.control),
      !modifiers.contains(.option), !modifiers.contains(.command)
    {
      if modifiers.contains(.shift) {
        window?.selectPreviousKeyView(self)
      } else {
        window?.selectNextKeyView(self)
      }
      return
    }
    super.keyDown(with: event)
  }

  func installPreset(_ preset: String) {
    guard !hasMarkedText() else { return }
    breakUndoCoalescing()
    presetUndoManager.removeAllActions()
    string = preset
    setSelectedRange(NSRange(location: 0, length: 0))
    // The previous selection and typing runs describe different bytes now.
    presetUndoManager.removeAllActions()
  }
}
