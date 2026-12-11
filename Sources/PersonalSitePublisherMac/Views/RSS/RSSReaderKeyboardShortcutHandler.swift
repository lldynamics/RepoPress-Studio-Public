import AppKit
import SwiftUI

enum RSSReaderTriageShortcut: Equatable, Sendable {
  case nextArticle
  case previousArticle
  case toggleRead
  case toggleStarred
  case openOriginal
  case toggleFullText
  case findInPage
}

enum RSSReaderKeyboardShortcutMapper {
  static func action(
    forCharacters characters: String?,
    modifierFlags: NSEvent.ModifierFlags,
    isEditingText: Bool,
    hasAttachedSheet: Bool
  ) -> RSSReaderTriageShortcut? {
    guard !hasAttachedSheet else { return nil }
    let normalizedModifiers = modifierFlags.intersection([.command, .control, .option, .shift])
    guard let key = characters?.lowercased(), !key.isEmpty else { return nil }

    if normalizedModifiers == [.command], key == "f" {
      return .findInPage
    }
    guard !isEditingText, normalizedModifiers.isEmpty else {
      return nil
    }
    switch key {
    case "j": return .nextArticle
    case "k": return .previousArticle
    case "m": return .toggleRead
    case "s": return .toggleStarred
    case "v": return .openOriginal
    case "g": return .toggleFullText
    default: return nil
    }
  }

  static func isTextInputResponder(_ responder: NSResponder?) -> Bool {
    responder is NSText || responder is NSTextField
  }

  @MainActor
  static func handleLocalKeyEvent(
    _ event: NSEvent,
    hostWindow: NSWindow? = nil,
    keyWindow: NSWindow? = NSApp.keyWindow,
    requiresHostWindowMatch: Bool = false,
    onAction: (RSSReaderTriageShortcut) -> Void
  ) -> NSEvent? {
    let window: NSWindow
    if requiresHostWindowMatch {
      guard let hostWindow, hostWindow.isVisible else { return event }
      guard let eventWindow = event.window ?? keyWindow, eventWindow === hostWindow else {
        return event
      }
      if let keyWindow, keyWindow !== hostWindow {
        return event
      }
      if hostWindow.childWindows?.contains(where: \.isKeyWindow) == true {
        return event
      }
      window = hostWindow
    } else {
      guard let fallbackWindow = event.window ?? keyWindow else { return event }
      if let hostWindow, fallbackWindow !== hostWindow {
        return event
      }
      window = fallbackWindow
    }
    let isEditingText = isTextInputResponder(window.firstResponder)
    guard
      let shortcut = action(
        forCharacters: event.charactersIgnoringModifiers,
        modifierFlags: event.modifierFlags,
        isEditingText: isEditingText,
        hasAttachedSheet: window.attachedSheet != nil
      )
    else {
      return event
    }
    onAction(shortcut)
    return nil
  }
}

@MainActor
private final class RSSKeyboardHostWindowBox: ObservableObject {
  weak var window: NSWindow?
  var onAction: ((RSSReaderTriageShortcut) -> Void)?
  private var monitor: Any?

  func setMonitoringEnabled(_ enabled: Bool) {
    if enabled {
      guard monitor == nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        let consumed = MainActor.assumeIsolated {
          guard let self, let onAction = self.onAction else { return false }
          return RSSReaderKeyboardShortcutMapper.handleLocalKeyEvent(
            event,
            hostWindow: self.window,
            requiresHostWindowMatch: true,
            onAction: onAction
          ) == nil
        }
        return consumed ? nil : event
      }
    } else {
      removeMonitor()
    }
  }

  func removeMonitor() {
    if let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
  }
}

private struct RSSKeyboardHostWindowProbe: NSViewRepresentable {
  let box: RSSKeyboardHostWindowBox
  let isEnabled: Bool
  let onAction: (RSSReaderTriageShortcut) -> Void

  final class ProbeView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil {
        onWindowChange?(nil)
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      onWindowChange?(window)
    }
  }

  func makeNSView(context: Context) -> ProbeView {
    let view = ProbeView(frame: .zero)
    box.onAction = onAction
    view.onWindowChange = { [weak box] window in
      box?.window = window
      if window == nil { box?.removeMonitor() }
    }
    box.window = view.window
    box.setMonitoringEnabled(isEnabled)
    return view
  }

  func updateNSView(_ nsView: ProbeView, context: Context) {
    box.onAction = onAction
    if box.window !== nsView.window {
      box.window = nsView.window
    }
    box.setMonitoringEnabled(isEnabled)
  }

  static func dismantleNSView(_ nsView: ProbeView, coordinator: ()) {
    nsView.onWindowChange?(nil)
  }
}

private struct RSSReaderKeyboardTriageModifier: ViewModifier {
  let isEnabled: Bool
  let onAction: (RSSReaderTriageShortcut) -> Void
  @StateObject private var hostWindowBox = RSSKeyboardHostWindowBox()

  func body(content: Content) -> some View {
    content
      .background(
        RSSKeyboardHostWindowProbe(box: hostWindowBox, isEnabled: isEnabled, onAction: onAction)
          .frame(width: 0, height: 0)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      )
      .onAppear {
        hostWindowBox.onAction = onAction
        hostWindowBox.setMonitoringEnabled(isEnabled)
      }
      .onChange(of: isEnabled) { _, enabled in
        hostWindowBox.setMonitoringEnabled(enabled)
      }
      .onDisappear { hostWindowBox.removeMonitor() }
  }
}

extension View {
  func rssReaderKeyboardTriage(
    isEnabled: Bool,
    onAction: @escaping (RSSReaderTriageShortcut) -> Void
  ) -> some View {
    modifier(RSSReaderKeyboardTriageModifier(isEnabled: isEnabled, onAction: onAction))
  }
}
