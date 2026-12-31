import SwiftUI

/// The complete allow-list for custom workbench motion.
///
/// Navigation, hover, focus, pressing, and ambient activity intentionally have
/// no intent here. Those interactions should update immediately and rely on
/// native selection, focus, and progress affordances instead of custom motion.
enum WorkbenchMotionIntent: CaseIterable, Equatable, Sendable {
  case statusChange
  case drawerPresentation
  case taskCompletion
}

enum WorkbenchMotionStyle: Equatable, Sendable {
  case none
  case quickFade
  case drawerSlide
  case completionBounce
}

struct WorkbenchMotionPolicy: Equatable, Sendable {
  let reduceMotion: Bool

  func style(for intent: WorkbenchMotionIntent) -> WorkbenchMotionStyle {
    guard !reduceMotion else { return .none }

    switch intent {
    case .statusChange:
      return .quickFade
    case .drawerPresentation:
      return .drawerSlide
    case .taskCompletion:
      return .completionBounce
    }
  }
}

enum WorkbenchMotion {
  static let fadeDuration: TimeInterval = 0.14

  static func imageOpacity(elapsed: TimeInterval) -> CGFloat {
    let progress = min(1, max(0, elapsed / fadeDuration))
    return 1 - (1 - progress) * (1 - progress)
  }

  static func imageTransaction(wasCached: Bool, reduceMotion: Bool) -> Transaction {
    let immediate = wasCached || reduceMotion
    var result = Transaction(animation: animation(for: .statusChange, reduceMotion: immediate))
    result.disablesAnimations = immediate
    return result
  }

  static func animation(
    for intent: WorkbenchMotionIntent,
    reduceMotion: Bool
  ) -> Animation? {
    switch WorkbenchMotionPolicy(reduceMotion: reduceMotion).style(for: intent) {
    case .none:
      return nil
    case .quickFade:
      return .easeOut(duration: fadeDuration)
    case .drawerSlide:
      return .easeInOut(duration: 0.20)
    case .completionBounce:
      return .spring(response: 0.20, dampingFraction: 0.70)
    }
  }

  static func statusTransition(reduceMotion: Bool) -> AnyTransition {
    WorkbenchMotionPolicy(reduceMotion: reduceMotion).style(for: .statusChange) == .none
      ? .identity
      : .opacity
  }
}

/// A receipt belongs to one control. A late timeout must not clear a newer receipt.
struct WorkbenchActionFeedback: Equatable {
  private(set) var revision: UInt64 = 0
  private(set) var succeeded = false

  mutating func record(success: Bool) {
    revision &+= 1
    succeeded = success
  }

  mutating func expire(_ expected: UInt64) {
    if revision == expected { succeeded = false }
  }
}

/// The glyph alone reacts to a completion. Labels, hit areas and editor layout stay put.
struct WorkbenchCompletionIcon: View {
  let symbol: String
  let revision: UInt64
  let succeeded: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    presentation(reduceMotion: reduceMotion)
  }

  @ViewBuilder
  func presentation(reduceMotion: Bool) -> some View {
    if reduceMotion {
      Image(systemName: symbol).transaction { transaction in
        transaction.disablesAnimations = true
        transaction.animation = nil
      }
    } else {
      Image(systemName: symbol)
        .phaseAnimator([false, true], trigger: revision) { content, raised in
          content.scaleEffect(raised && succeeded ? 1.13 : 1)
        } animation: { _ in
          succeeded
            ? WorkbenchMotion.animation(for: .taskCompletion, reduceMotion: reduceMotion) : nil
        }
        .transaction { transaction in
          if !succeeded {
            transaction.disablesAnimations = true
            transaction.animation = nil
          }
        }
    }
  }
}

/// Measure the resting copy symbol, including its baseline. The checkmark can
/// pulse inside the overlay without resizing a button or its surrounding row.
struct WorkbenchCopyIcon: View {
  let feedback: WorkbenchActionFeedback

  var body: some View {
    Image(systemName: "doc.on.doc")
      .opacity(feedback.succeeded ? 0 : 1)
      .overlay {
        WorkbenchCompletionIcon(
          symbol: "checkmark", revision: feedback.revision, succeeded: feedback.succeeded
        )
        .fixedSize()
        .opacity(feedback.succeeded ? 1 : 0)
      }
      .frame(minWidth: 16)
      .accessibilityHidden(true)
  }
}

/// Reserve a localized label's width without crossfading two strings. A longer
/// error can still take its intrinsic width and trigger the compact layout.
struct WorkbenchFeedbackText: View {
  let text: String
  let widthReference: LocalizedStringKey

  var body: some View {
    ZStack(alignment: .leading) {
      Text(widthReference).hidden().accessibilityHidden(true)
      Text(verbatim: text)
    }
    .lineLimit(1)
    .fixedSize(horizontal: true, vertical: false)
    .contentTransition(.identity)
    .transaction { transaction in
      transaction.animation = nil
      transaction.disablesAnimations = true
    }
  }
}

/// Use the operation's actual result, including the pasteboard's return value.
/// Feedback expires with this view, without an unstructured timer on every click.
struct WorkbenchFeedbackButton<Label: View>: View {
  let perform: () -> Bool
  @ViewBuilder let label: (WorkbenchActionFeedback) -> Label
  @State private var feedback = WorkbenchActionFeedback()

  var body: some View {
    Button {
      feedback.record(success: perform())
    } label: {
      label(feedback)
    }
    .workbenchFeedbackExpiry($feedback)
  }
}

extension View {
  func workbenchFeedbackExpiry(_ feedback: Binding<WorkbenchActionFeedback>) -> some View {
    let receipt = feedback.wrappedValue
    return task(id: receipt.revision) { @MainActor in
      guard receipt.succeeded else { return }
      do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
      guard !Task.isCancelled else { return }
      feedback.wrappedValue.expire(receipt.revision)
    }
  }
}

extension WorkbenchMotion {
  static func disclosureTransaction(reduceMotion: Bool) -> Transaction {
    var result = Transaction(
      animation: animation(for: .drawerPresentation, reduceMotion: reduceMotion))
    result.disablesAnimations = reduceMotion
    return result
  }
}
