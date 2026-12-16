import AppKit
import SwiftUI
import XCTest

/// In-process accessibility interaction with an isolated hosted SwiftUI view.
/// Uses the same native actions VoiceOver invokes rather than reaching into
/// private SwiftUI State or calling a copy of a view's action closure.
@MainActor
final class EditorAccessibilityFixture {
  let window: NSWindow

  private static var didEnableAccessibility = false

  private static func enableAccessibility() {
    guard !didEnableAccessibility else { return }
    let application = NSApplication.shared
    // A read-only client querying this test process activates SwiftUI's AX
    // nodes. Service that query through AppKit's native event loop; no system
    // preferences, private AX attributes, or other applications are accessed.
    let client = Process()
    client.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    client.arguments = [
      "-c",
      """
      import ctypes, os, sys, time
      parent = int(sys.argv[1])
      if parent != os.getppid():
          sys.exit(2)
      cf = ctypes.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
      ax = ctypes.CDLL('/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices')
      cf.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
      cf.CFStringCreateWithCString.restype = ctypes.c_void_p
      cf.CFRelease.argtypes = [ctypes.c_void_p]
      ax.AXUIElementCreateApplication.argtypes = [ctypes.c_int]
      ax.AXUIElementCreateApplication.restype = ctypes.c_void_p
      ax.AXUIElementCopyAttributeValue.argtypes = [
          ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)]
      app = ax.AXUIElementCreateApplication(parent)
      key = cf.CFStringCreateWithCString(None, b'AXChildren', 0x08000100)
      # The AX client can arrive before the first AppKit event. Retry
      # cannotComplete/noValue only, within the original parent deadline.
      ax.AXUIElementSetMessagingTimeout.argtypes = [ctypes.c_void_p, ctypes.c_float]
      ax.AXUIElementSetMessagingTimeout(app, 0.35)
      deadline = time.monotonic() + 2
      while True:
          value = ctypes.c_void_p()
          status = ax.AXUIElementCopyAttributeValue(app, key, ctypes.byref(value))
          if value.value:
              cf.CFRelease(value)
          if status not in (-25204, -25212) or time.monotonic() >= deadline:
              break
          time.sleep(0.04)
      cf.CFRelease(key)
      cf.CFRelease(app)
      sys.exit(0 if status == 0 else 1)
      """,
      String(ProcessInfo.processInfo.processIdentifier),
    ]
    client.standardOutput = FileHandle.nullDevice
    client.standardError = FileHandle.nullDevice
    do {
      try client.run()
    } catch {
      XCTFail("Cannot start the test process accessibility client: \(error)")
      return
    }
    let deadline = Date().addingTimeInterval(3)
    let timer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { _ in
      MainActor.assumeIsolated {
        guard !client.isRunning || Date() >= deadline else { return }
        application.stop(nil)
        if let event = NSEvent.otherEvent(
          with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)
        {
          application.postEvent(event, atStart: false)
        }
      }
    }
    application.run()
    timer.invalidate()
    if client.isRunning { client.terminate() }
    client.waitUntilExit()
    XCTAssertEqual(
      client.terminationStatus, 0, "Cannot activate the test process accessibility tree")
    didEnableAccessibility = client.terminationStatus == 0
  }

  init<Content: View>(_ content: Content, width: CGFloat = 900, height: CGFloat = 700) {
    _ = NSApplication.shared
    window = NSWindow(
      contentRect: NSRect(x: 30, y: 30, width: width, height: height),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = NSHostingView(
      rootView: content.environment(\.locale, Locale(identifier: "zh-Hans"))
        .frame(width: width, height: height))
    window.makeKeyAndOrderFront(nil)
    window.contentView?.layoutSubtreeIfNeeded()
    Self.enableAccessibility()
  }

  func tearDown() {
    for child in window.childWindows ?? [] { child.orderOut(nil) }
    window.contentView = NSHostingView(rootView: EmptyView())
    window.orderOut(nil)
  }

  func elements(includePopovers: Bool = false) -> [EditorAccessibilityElement] {
    window.contentView?.layoutSubtreeIfNeeded()
    let roots: [Any] =
      includePopovers
      ? NSApplication.shared.windows.filter { $0.isVisible }.compactMap(\.contentView)
      : [window.contentView as Any].compactMap { $0 as? NSView }
    var visited = Set<ObjectIdentifier>()
    var result: [EditorAccessibilityElement] = []
    func visit(_ object: Any) {
      let node = object as AnyObject
      guard visited.insert(ObjectIdentifier(node)).inserted else { return }
      let element = EditorAccessibilityElement(object: node)
      result.append(element)
      for child in element.children { visit(child) }
      // AppKit containers can expose ignored descendants only via their view
      // hierarchy; keep both walks and deduplicate the actual native objects.
      if let view = object as? NSView {
        for child in view.subviews { visit(child) }
      }
    }
    for root in roots { visit(root) }
    return result
  }

  func element(
    label: String? = nil, identifier: String? = nil, includePopovers: Bool = false,
    role: NSAccessibility.Role? = nil
  ) -> EditorAccessibilityElement? {
    let matches = elements(includePopovers: includePopovers).filter {
      (label == nil || $0.accessibilityLabel() == label)
        && (identifier == nil || $0.accessibilityIdentifier() == identifier)
        && (role == nil || $0.accessibilityRole() == role)
    }
    return matches.first
  }

  @discardableResult
  func press(
    label: String? = nil, identifier: String? = nil, includePopovers: Bool = false,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> EditorAccessibilityElement {
    let target = try XCTUnwrap(
      element(label: label, identifier: identifier, includePopovers: includePopovers),
      "Missing accessible control \(identifier ?? label ?? "unnamed")",
      file: file, line: line)
    XCTAssertTrue(target.isAccessibilityEnabled(), file: file, line: line)
    if let control = target.object as? NSControl {
      control.performClick(nil)
    } else {
      XCTAssertTrue(target.accessibilityPerformPress(), file: file, line: line)
    }
    return target
  }

  func wait(
    timeout: Duration = .seconds(3),
    _ condition: @MainActor () -> Bool,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(condition(), "Hosted UI did not reach its expected state", file: file, line: line)
  }
}

/// SwiftUI's AccessibilityNode implements the Objective-C accessibility
/// selectors but does not declare NSAccessibilityProtocol conformance. Keep a
/// typed adapter around the real native node instead of dropping those nodes.
@MainActor
struct EditorAccessibilityElement {
  let object: AnyObject

  var children: [Any] { object.accessibilityChildren?() ?? [] }
  func accessibilityLabel() -> String? { object.accessibilityLabel?() }
  func accessibilityIdentifier() -> String? { object.accessibilityIdentifier?() }
  func accessibilityRole() -> NSAccessibility.Role? { object.accessibilityRole?() }
  func accessibilityValue() -> Any? { object.accessibilityValue?() }
  func isAccessibilityEnabled() -> Bool { object.isAccessibilityEnabled?() ?? false }
  func accessibilityPerformPress() -> Bool { object.accessibilityPerformPress?() ?? false }
  func setAccessibilityValue(_ value: Any) { object.setAccessibilityValue?(value) }

  func enterText(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let field = try XCTUnwrap(
      (object as? NSTextField) ?? (object as? NSCell)?.controlView as? NSTextField,
      "Expected a native text input", file: file, line: line)
    let window = try XCTUnwrap(field.window, file: file, line: line)
    XCTAssertTrue(window.makeFirstResponder(field), file: file, line: line)
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, file: file, line: line)
    editor.selectAll(nil)
    editor.insertText(text, replacementRange: editor.selectedRange())
    field.validateEditing()
    window.makeFirstResponder(nil)
  }
}
