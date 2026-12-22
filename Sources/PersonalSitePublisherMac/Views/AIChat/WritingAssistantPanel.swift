import AppKit
import SwiftUI

/// A separate panel owned by exactly one workbench. Removing the presenter
/// closes the panel and releases its hosted inspector.
struct WritingAssistantPanel<Content: View>: NSViewRepresentable {
  @Binding var presented: Bool
  let content: Content

  func makeCoordinator() -> Coordinator { Coordinator(presented: $presented) }
  func makeNSView(context: Context) -> NSView { NSView() }
  func updateNSView(_ view: NSView, context: Context) {
    context.coordinator.update(presented ? content : nil)
  }
  static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
    coordinator.update(nil)
  }

  @MainActor final class Coordinator: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var host: NSHostingController<Content>?
    private let presented: Binding<Bool>
    init(presented: Binding<Bool>) { self.presented = presented }

    func update(_ content: Content?) {
      guard let content else {
        panel?.delegate = nil
        panel?.close()
        panel = nil
        host = nil
        return
      }
      if let host {
        host.rootView = content
        return
      }
      let window = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 460, height: 640),
        styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered,
        defer: false)
      let controller = NSHostingController(rootView: content)
      controller.sizingOptions = []
      window.contentViewController = controller
      window.title = String(localized: "AI 助手")
      window.minSize = NSSize(width: 360, height: 420)
      window.isFloatingPanel = true
      window.isReleasedWhenClosed = false
      window.delegate = self
      window.center()
      host = controller
      panel = window
      window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
      panel = nil
      host = nil
      presented.wrappedValue = false
    }
  }
}
