#if DEBUG || SCREENSHOT_CAPTURE_BUILD
  import AppKit
  import OSLog

  extension MarkdownEditorScrollView {
    fileprivate enum PerformanceAutoScrollPattern: String {
      case forward
      case pingPong = "ping-pong"
      case loop
    }

    private struct PerformanceAutoTypingEdit {
      let range: NSRange
      let replacement: String
      let operation: String
      let unicodeClass: String
    }

    private static let performanceAutoScrollEnvironmentKey =
      "PERSONAL_SITE_PUBLISHER_PERFORMANCE_AUTO_SCROLL"
    private static let performanceAutoScrollDurationEnvironmentKey =
      "PERSONAL_SITE_PUBLISHER_PERFORMANCE_AUTO_SCROLL_DURATION_SECONDS"
    private static let performanceAutoScrollStartDelayEnvironmentKey =
      "PERSONAL_SITE_PUBLISHER_PERFORMANCE_AUTO_SCROLL_START_DELAY_SECONDS"
    private static let performanceAutoScrollPatternEnvironmentKey =
      "PERSONAL_SITE_PUBLISHER_PERFORMANCE_AUTO_SCROLL_PATTERN"
    private static let performanceAutoScrollCyclesEnvironmentKey =
      "PERSONAL_SITE_PUBLISHER_PERFORMANCE_AUTO_SCROLL_CYCLES"
    private static let performanceAutoTypingEnvironmentKey =
      "PERSONAL_SITE_PUBLISHER_PERFORMANCE_AUTO_TYPING"
    private static let performanceAutoTypingStartDelayEnvironmentKey =
      "PERSONAL_SITE_PUBLISHER_PERFORMANCE_AUTO_TYPING_START_DELAY_SECONDS"
    private static let performanceAutoTypingIntervalEnvironmentKey =
      "PERSONAL_SITE_PUBLISHER_PERFORMANCE_AUTO_TYPING_INTERVAL_MILLISECONDS"
    private static let performanceAutoTypingEditsEnvironmentKey =
      "PERSONAL_SITE_PUBLISHER_PERFORMANCE_AUTO_TYPING_EDITS"
    private static let performanceAutoTypingSettleDelayEnvironmentKey =
      "PERSONAL_SITE_PUBLISHER_PERFORMANCE_AUTO_TYPING_SETTLE_DELAY_SECONDS"
    private static let performanceSignposter = OSSignposter(
      subsystem: "com.jinfang.PersonalSitePublisherMac",
      category: "MarkdownPerformanceHarness"
    )

    /// Each scroll view owns its timers and signpost intervals for the lifetime of the view.
    @MainActor
    final class PerformanceInteraction {
      fileprivate var scrollStartWorkItem: DispatchWorkItem?
      fileprivate var scrollTimer: Timer?
      fileprivate var scrollIntervalState: OSSignpostIntervalState?
      fileprivate var scrollStartTime: TimeInterval?
      fileprivate var scrollStepCount = 0
      fileprivate var scrollTargetLocation = 0
      fileprivate var scrollPattern = PerformanceAutoScrollPattern.pingPong
      fileprivate var scrollCycleCount = 1
      fileprivate var scrollCompletedCycleCount = 0
      fileprivate var typingStartWorkItem: DispatchWorkItem?
      fileprivate var typingTimer: Timer?
      fileprivate var typingIntervalState: OSSignpostIntervalState?
      fileprivate var typingStopWorkItem: DispatchWorkItem?
      fileprivate var typingEditCount = 0
      fileprivate var typingRequestedEditCount = 0
      fileprivate var typingHasStarted = false
    }

    private static var isPerformanceAutoScrollEnabled: Bool {
      let value = (ProcessInfo.processInfo.environment[performanceAutoScrollEnvironmentKey] ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
      return value == "1" || value == "true" || value == "yes"
    }

    private static var isPerformanceAutoTypingEnabled: Bool {
      let value = (ProcessInfo.processInfo.environment[performanceAutoTypingEnvironmentKey] ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
      return value == "1" || value == "true" || value == "yes"
    }

    private static var performanceAutoScrollDuration: TimeInterval {
      let configured = ProcessInfo.processInfo.environment[
        performanceAutoScrollDurationEnvironmentKey
      ].flatMap(Double.init)
      return min(max(configured ?? 12, 1), 120)
    }

    private static var performanceAutoScrollStartDelay: TimeInterval {
      let configured = ProcessInfo.processInfo.environment[
        performanceAutoScrollStartDelayEnvironmentKey
      ].flatMap(Double.init)
      return min(max(configured ?? 4, 0.5), 15)
    }

    private static var performanceAutoScrollPattern: PerformanceAutoScrollPattern {
      let configured = ProcessInfo.processInfo.environment[
        performanceAutoScrollPatternEnvironmentKey
      ]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      return PerformanceAutoScrollPattern(rawValue: configured ?? "") ?? .pingPong
    }

    private static var performanceAutoScrollCycles: Int {
      let configured = ProcessInfo.processInfo.environment[
        performanceAutoScrollCyclesEnvironmentKey
      ].flatMap(Int.init)
      return min(max(configured ?? 4, 1), 32)
    }

    private static var performanceAutoTypingStartDelay: TimeInterval {
      let configured = ProcessInfo.processInfo.environment[
        performanceAutoTypingStartDelayEnvironmentKey
      ].flatMap(Double.init)
      return min(max(configured ?? 4, 0.5), 15)
    }

    private static var performanceAutoTypingInterval: TimeInterval {
      let configured = ProcessInfo.processInfo.environment[
        performanceAutoTypingIntervalEnvironmentKey
      ].flatMap(Double.init)
      return min(max((configured ?? 120) / 1_000, 0.016), 2)
    }

    private static var performanceAutoTypingEdits: Int {
      let configured = ProcessInfo.processInfo.environment[
        performanceAutoTypingEditsEnvironmentKey
      ].flatMap(Int.init)
      return min(max(configured ?? 24, 6), 240)
    }

    private static var performanceAutoTypingSettleDelay: TimeInterval {
      let configured = ProcessInfo.processInfo.environment[
        performanceAutoTypingSettleDelayEnvironmentKey
      ].flatMap(Double.init)
      return min(max(configured ?? 0.5, 0.1), 2)
    }

    func stopPerformanceInteraction() {
      stopPerformanceAutoScroll()
      stopPerformanceAutoTyping()
    }

    func schedulePerformanceInteractionIfNeeded() {
      guard !(Self.isPerformanceAutoScrollEnabled && Self.isPerformanceAutoTypingEnabled) else {
        return
      }
      if Self.isPerformanceAutoTypingEnabled {
        schedulePerformanceAutoTypingIfNeeded()
      } else {
        schedulePerformanceAutoScrollIfNeeded()
      }
    }

    private func schedulePerformanceAutoScrollIfNeeded() {
      guard Self.isPerformanceAutoScrollEnabled,
        window != nil,
        performance.scrollTimer == nil,
        performance.scrollStartWorkItem == nil,
        performanceScrollableDocumentLength > 1
      else {
        return
      }

      let workItem = DispatchWorkItem { [weak self] in
        self?.startPerformanceAutoScroll()
      }
      performance.scrollStartWorkItem = workItem
      DispatchQueue.main.asyncAfter(
        deadline: .now() + Self.performanceAutoScrollStartDelay,
        execute: workItem
      )
    }

    private func schedulePerformanceAutoTypingIfNeeded() {
      guard Self.isPerformanceAutoTypingEnabled,
        window != nil,
        performance.typingTimer == nil,
        performance.typingStartWorkItem == nil,
        !performance.typingHasStarted,
        performanceScrollableDocumentLength > 1
      else {
        return
      }

      let workItem = DispatchWorkItem { [weak self] in
        self?.startPerformanceAutoTyping()
      }
      performance.typingStartWorkItem = workItem
      DispatchQueue.main.asyncAfter(
        deadline: .now() + Self.performanceAutoTypingStartDelay,
        execute: workItem
      )
    }

    private func startPerformanceAutoScroll() {
      performance.scrollStartWorkItem = nil
      guard Self.isPerformanceAutoScrollEnabled,
        window != nil,
        performance.scrollTimer == nil,
        performanceScrollableDocumentLength > 1
      else {
        return
      }

      let signpostID = Self.performanceSignposter.makeSignpostID()
      performance.scrollPattern = Self.performanceAutoScrollPattern
      performance.scrollCycleCount =
        performance.scrollPattern == .forward
        ? 1
        : Self.performanceAutoScrollCycles
      performance.scrollCompletedCycleCount = 0
      performance.scrollIntervalState = Self.performanceSignposter.beginInterval(
        "AutoScroll",
        id: signpostID,
        "documentLength: \(self.performanceScrollableDocumentLength, privacy: .public), viewportHeight: \(self.contentView.bounds.height, privacy: .public), pattern: \(self.performance.scrollPattern.rawValue, privacy: .public), cycles: \(self.performance.scrollCycleCount, privacy: .public)"
      )
      performance.scrollStepCount = 0
      performance.scrollTargetLocation = 0
      performance.scrollStartTime = ProcessInfo.processInfo.systemUptime
      if MarkdownTextKit2ReadOnlyPresentationPolicy.isEnabled,
        let textView = documentView as? NSTextView
      {
        // Cycle the derived document after Instruments has attached so the
        // native presentation install is observable inside the AutoScroll
        // interval. The ordinary app never enters this capture-only branch.
        _ = window?.makeFirstResponder(textView)
        _ = window?.makeFirstResponder(nil)
      }
      let interval: TimeInterval = 1.0 / 30.0
      let timer = Timer(
        timeInterval: interval,
        target: self,
        selector: #selector(performPerformanceAutoScrollStep),
        userInfo: nil,
        repeats: true
      )
      performance.scrollTimer = timer
      RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func performPerformanceAutoScrollStep() {
      guard window != nil,
        let textView = documentView as? NSTextView
      else {
        stopPerformanceAutoScroll()
        return
      }
      let documentLength = (textView.string as NSString).length
      guard documentLength > 1,
        let startTime = performance.scrollStartTime
      else {
        stopPerformanceAutoScroll()
        return
      }
      let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startTime)
      let progress = min(elapsed / Self.performanceAutoScrollDuration, 1)
      let cycleProgress = min(
        progress * Double(performance.scrollCycleCount),
        Double(performance.scrollCycleCount)
      )
      performance.scrollCompletedCycleCount = min(
        performance.scrollCycleCount,
        Int(cycleProgress.rounded(.down))
      )
      let cycleIndex = min(
        max(Int(cycleProgress.rounded(.down)), 0),
        performance.scrollCycleCount - 1
      )
      let fraction =
        cycleProgress >= Double(performance.scrollCycleCount)
        ? 1
        : cycleProgress - Double(cycleIndex)
      let movesForward: Bool
      switch performance.scrollPattern {
      case .forward, .loop:
        movesForward = true
      case .pingPong:
        movesForward = cycleIndex.isMultiple(of: 2)
      }
      let normalizedProgress = movesForward ? fraction : 1 - fraction
      performance.scrollTargetLocation = min(
        documentLength - 1,
        max(0, Int(Double(documentLength - 1) * normalizedProgress))
      )
      // Trackpad, wheel, and scrollbar interactions move the clip view in
      // document coordinates. Resolving a far-away character range on every
      // 30 Hz harness tick instead asks TextKit to synchronously bridge all
      // intervening layout fragments, which measures an artificial seek path
      // rather than viewport scrolling.
      let maximumOffset = max(0, textView.frame.height - contentView.bounds.height)
      let recordsMeasuredStep = (performance.scrollStepCount + 1).isMultiple(of: 15)
      let measuredStepInterval =
        recordsMeasuredStep
        ? Self.performanceSignposter.beginInterval(
          "AutoScrollStep",
          id: Self.performanceSignposter.makeSignpostID()
        )
        : nil
      contentView.scroll(
        to: NSPoint(
          x: contentView.bounds.minX,
          y: maximumOffset * normalizedProgress
        )
      )
      reflectScrolledClipView(contentView)
      performance.scrollStepCount += 1
      if let measuredStepInterval {
        Self.performanceSignposter.endInterval(
          "AutoScrollStep",
          measuredStepInterval,
          "stepIndex: \(self.performance.scrollStepCount, privacy: .public)"
        )
      }
      if progress >= 1 {
        stopPerformanceAutoScroll()
      }
    }

    private func startPerformanceAutoTyping() {
      performance.typingStartWorkItem = nil
      guard Self.isPerformanceAutoTypingEnabled,
        window != nil,
        performance.typingTimer == nil,
        !performance.typingHasStarted,
        performanceScrollableDocumentLength > 1
      else {
        return
      }

      performance.typingHasStarted = true
      performance.typingEditCount = 0
      performance.typingRequestedEditCount = Self.performanceAutoTypingEdits
      if let textView = documentView as? NSTextView {
        _ = window?.makeFirstResponder(textView)
      }
      let signpostID = Self.performanceSignposter.makeSignpostID()
      performance.typingIntervalState = Self.performanceSignposter.beginInterval(
        "AutoTyping",
        id: signpostID,
        "documentLength: \(self.performanceScrollableDocumentLength, privacy: .public), requestedEdits: \(self.performance.typingRequestedEditCount, privacy: .public), mode: programmatic, imeComposition: false"
      )
      let timer = Timer(
        timeInterval: Self.performanceAutoTypingInterval,
        target: self,
        selector: #selector(performPerformanceAutoTypingStep),
        userInfo: nil,
        repeats: true
      )
      performance.typingTimer = timer
      RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func performPerformanceAutoTypingStep() {
      guard window != nil,
        let textView = documentView as? NSTextView,
        performance.typingEditCount < performance.typingRequestedEditCount
      else {
        stopPerformanceAutoTyping()
        return
      }
      guard
        let edit = performanceAutoTypingEdit(
          at: performance.typingEditCount,
          in: textView.string
        ),
        NSMaxRange(edit.range) <= (textView.string as NSString).length
      else {
        stopPerformanceAutoTyping()
        return
      }

      let editIndex = performance.typingEditCount + 1
      #if SCREENSHOT_CAPTURE_BUILD
        let drawInterval = Self.performanceSignposter.beginInterval(
          "AutoTypingToDraw", id: Self.performanceSignposter.makeSignpostID(),
          "editIndex: \(editIndex, privacy: .public)")
      #endif
      let stepIntervalState = Self.performanceSignposter.beginInterval(
        "AutoTypingStep",
        id: Self.performanceSignposter.makeSignpostID(),
        "editIndex: \(editIndex, privacy: .public), operation: \(edit.operation, privacy: .public), replacedUTF16Length: \(edit.range.length, privacy: .public), replacementUTF16Length: \((edit.replacement as NSString).length, privacy: .public), unicode: \(edit.unicodeClass, privacy: .public)"
      )
      textView.insertText(edit.replacement, replacementRange: edit.range)
      Self.performanceSignposter.endInterval(
        "AutoTypingStep",
        stepIntervalState,
        "editIndex: \(editIndex, privacy: .public), completed: true"
      )
      #if SCREENSHOT_CAPTURE_BUILD
        // A later edit can supersede the previous one before AppKit draws.
        // Leave the earlier interval unmatched instead of crediting it twice.
        (textView as? DroppableMarkdownTextView)?.onNextTypingDraw {
          Self.performanceSignposter.endInterval(
            "AutoTypingToDraw", drawInterval, "editIndex: \(editIndex, privacy: .public)")
        }
      #endif
      let selectedLocation = min(
        edit.range.location + (edit.replacement as NSString).length,
        (textView.string as NSString).length
      )
      textView.setSelectedRange(NSRange(location: selectedLocation, length: 0))
      performance.typingEditCount += 1
      if performance.typingEditCount >= performance.typingRequestedEditCount {
        schedulePerformanceAutoTypingStop()
      }
    }

    private func schedulePerformanceAutoTypingStop() {
      performance.typingTimer?.invalidate()
      performance.typingTimer = nil
      performance.typingStopWorkItem?.cancel()
      let workItem = DispatchWorkItem { [weak self] in
        self?.stopPerformanceAutoTyping()
      }
      performance.typingStopWorkItem = workItem
      DispatchQueue.main.asyncAfter(
        deadline: .now() + Self.performanceAutoTypingSettleDelay,
        execute: workItem
      )
    }

    private func performanceAutoTypingEdit(
      at index: Int,
      in text: String
    ) -> PerformanceAutoTypingEdit? {
      let source = text as NSString
      let marker = source.range(of: "offscreen attribute writes bounded")
      guard marker.location != NSNotFound else { return nil }
      let insertionLocation = NSMaxRange(marker)
      let searchRange = NSRange(
        location: insertionLocation,
        length: max(0, source.length - insertionLocation)
      )
      let action: (match: String, replacement: String, operation: String, unicodeClass: String)
      switch index % 6 {
      case 0: action = ("", "增量", "insert-chinese", "chinese")
      case 1: action = ("", "🚀", "insert-emoji", "emoji")
      case 2: action = ("增量", "局部", "replace-chinese", "chinese")
      case 3: action = ("🚀", "", "delete-emoji", "emoji")
      case 4: action = ("局部", "增量", "replace-chinese", "chinese")
      default: action = ("增量", "", "delete-chinese", "chinese")
      }
      let range =
        action.match.isEmpty
        ? NSRange(location: insertionLocation, length: 0)
        : source.range(of: action.match, options: [], range: searchRange)
      guard range.location != NSNotFound else { return nil }
      return PerformanceAutoTypingEdit(
        range: range, replacement: action.replacement, operation: action.operation,
        unicodeClass: action.unicodeClass)
    }

    private func stopPerformanceAutoScroll() {
      performance.scrollStartWorkItem?.cancel()
      performance.scrollStartWorkItem = nil
      performance.scrollTimer?.invalidate()
      performance.scrollTimer = nil
      performance.scrollStartTime = nil
      guard let intervalState = performance.scrollIntervalState else { return }
      Self.performanceSignposter.endInterval(
        "AutoScroll",
        intervalState,
        "stepCount: \(self.performance.scrollStepCount, privacy: .public), completedCycles: \(self.performance.scrollCompletedCycleCount, privacy: .public), finalOffset: \(self.contentView.bounds.minY, privacy: .public)"
      )
      performance.scrollIntervalState = nil
    }

    private func stopPerformanceAutoTyping() {
      performance.typingStartWorkItem?.cancel()
      performance.typingStartWorkItem = nil
      performance.typingStopWorkItem?.cancel()
      performance.typingStopWorkItem = nil
      performance.typingTimer?.invalidate()
      performance.typingTimer = nil
      guard let intervalState = performance.typingIntervalState else { return }
      Self.performanceSignposter.endInterval(
        "AutoTyping",
        intervalState,
        "completedEdits: \(self.performance.typingEditCount, privacy: .public), requestedEdits: \(self.performance.typingRequestedEditCount, privacy: .public), mode: programmatic, imeComposition: false"
      )
      performance.typingIntervalState = nil
    }

    private var performanceScrollableDocumentLength: Int {
      guard let textView = documentView as? NSTextView else { return 0 }
      return (textView.string as NSString).length
    }
  }
#endif
