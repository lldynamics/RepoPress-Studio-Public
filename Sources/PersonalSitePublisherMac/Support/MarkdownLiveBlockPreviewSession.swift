import AppKit
import PublishingMarkdownCore

@MainActor
final class MarkdownLiveBlockPreviewSession {
  struct Key: Hashable {
    let kind: MarkdownLiveBlock.Kind
    let source: String
    let width: Int
    let fontSize: Int
    let dark: Bool
    let highContrast: Bool
  }
  private var images: [Key: NSImage] = [:]
  private var order: [Key] = []
  private var failures = Set<Key>()
  private var task: Task<Void, Never>?
  private var generation = UUID()
  private var renderer: MarkdownLiveBlockRenderer?
  var isEnabled = false {
    didSet { if !isEnabled { reset() } }
  }

  func reset() {
    cancelPending()
    renderer?.reset()
    renderer = nil
    images.removeAll()
    order.removeAll()
    failures.removeAll()
  }

  func cancelPending() {
    generation = UUID()
    task?.cancel()
    renderer?.cancel()
    task = nil
  }

  func image(
    for block: MarkdownLiveBlock, width: CGFloat, fontSize: CGFloat, dark: Bool,
    highContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
    onReady: @escaping @MainActor () -> Void
  ) -> NSImage? {
    guard isEnabled, width.isFinite, width >= 200, fontSize.isFinite else { return nil }
    let key = Key(
      kind: block.kind, source: block.source, width: Int(min(1200, width)),
      fontSize: Int(min(128, max(1, fontSize))),
      dark: dark, highContrast: highContrast)
    if let image = images[key] {
      order.removeAll { $0 == key }
      order.append(key)
      return image
    }
    guard task == nil, !failures.contains(key) else { return nil }
    let requestedGeneration = generation
    let renderer = renderer ?? MarkdownLiveBlockRenderer()
    self.renderer = renderer
    task = Task { @MainActor [weak self] in
      let result = await renderer.render(
        block, width: CGFloat(key.width), fontSize: CGFloat(key.fontSize), dark: dark)
      guard let self, !Task.isCancelled, self.generation == requestedGeneration else { return }
      self.task = nil
      if let result {
        // At most eight 1200 x 900 images, with a single WebKit job in flight.
        if self.order.count >= 8, let oldest = self.order.first {
          self.images.removeValue(forKey: oldest)
          self.order.removeFirst()
        }
        self.images[key] = result
        self.order.append(key)
      } else {
        if self.failures.count >= 80 { self.failures.removeAll() }
        self.failures.insert(key)
      }
      onReady()
    }
    return nil
  }
}
