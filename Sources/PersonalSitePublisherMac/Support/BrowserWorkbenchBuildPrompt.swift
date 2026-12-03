import AppKit
import SwiftUI

/// A nonmodal alert also works when the menu-bar app has no document window.
/// Revoking a session or quitting the application cancels its outstanding consent.
@MainActor
final class BrowserWorkbenchBuildPrompt: NSObject, NSWindowDelegate {
  private static var isPresenting = false
  private static var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

  private var retainedAlert: NSAlert?
  private var window: NSWindow?
  private var continuation: CheckedContinuation<Bool, Never>?

  func ask(siteName: String, repositoryPath: String, commands: [String]) async -> Bool {
    await ask(
      title: String(localized: "允许网页工作区在 Mac 上运行站点构建？"),
      detail: ([siteName, repositoryPath] + commands).joined(separator: "\n"),
      approve: String(localized: "允许运行本次构建"))
  }

  func ask(title: String, detail: String, approve: String = String(localized: "继续")) async -> Bool {
    await withPresentationLock {
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = detail
      alert.addButton(withTitle: String(localized: "取消"))
      alert.addButton(withTitle: approve)
      alert.buttons[0].target = self
      alert.buttons[0].action = #selector(cancel)
      alert.buttons[1].target = self
      alert.buttons[1].action = #selector(allow)
      retainedAlert = alert
      return await present(alert.window)
    }
  }

  func review<Content: View>(
    content: (@escaping () -> Void, @escaping () -> Void) -> Content
  ) async -> Bool {
    await withPresentationLock {
      let review = content(
        { [weak self] in self?.finish(false) }, { [weak self] in self?.finish(true) })
      let window = NSWindow(contentViewController: NSHostingController(rootView: review))
      window.setContentSize(NSSize(width: 680, height: 650))
      window.isReleasedWhenClosed = false
      return await present(window)
    }
  }

  private func withPresentationLock(_ operation: () async -> Bool) async -> Bool {
    guard await Self.acquireLock() else { return false }
    defer { Self.releaseLock() }
    guard !Task.isCancelled else { return false }
    return await operation()
  }

  static func acquireLock() async -> Bool {
    guard !Task.isCancelled else { return false }
    if !isPresenting {
      isPresenting = true
      return true
    }
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        waiters.append((id: id, continuation: continuation))
      }
    } onCancel: {
      Task { @MainActor in
        Self.cancelWaiter(id)
      }
    }
  }

  private static func cancelWaiter(_ id: UUID) {
    guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
    let waiter = waiters.remove(at: index)
    waiter.continuation.resume(returning: false)
  }

  static func releaseLock() {
    if !waiters.isEmpty {
      waiters.removeFirst().continuation.resume(returning: true)
    } else {
      isPresenting = false
    }
  }

  private func present(_ window: NSWindow) async -> Bool {
    guard !Task.isCancelled else {
      retainedAlert = nil
      return false
    }
    self.window = window
    let timer = Task {
      try await Task.sleep(for: .seconds(60))
      finish(false)
    }
    defer {
      timer.cancel()
      if continuation == nil {
        window.delegate = nil
        window.orderOut(nil)
        self.window = nil
        retainedAlert = nil
      }
    }
    return await withTaskCancellationHandler {
      guard !Task.isCancelled else { return false }
      return await withCheckedContinuation { continuation in
        self.continuation = continuation
        window.delegate = self
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
      }
    } onCancel: {
      Task { @MainActor in self.finish(false) }
    }
  }

  @objc private func cancel() { finish(false) }
  @objc private func allow() { finish(true) }
  func windowWillClose(_ notification: Notification) { finish(false) }

  private func finish(_ allowed: Bool) {
    let pending = continuation
    continuation = nil
    window?.delegate = nil
    window?.orderOut(nil)
    window = nil
    retainedAlert = nil
    pending?.resume(returning: allowed)
  }
}
