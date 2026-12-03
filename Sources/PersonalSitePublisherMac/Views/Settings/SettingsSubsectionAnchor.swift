import SwiftUI

/// A zero-height, stable target at the beginning of a Settings subsection.
///
/// ScrollView pages place this immediately before each subsection's content.
/// Form pages attach it to the first header or content block with
/// `settingsSubsectionAnchor(_:)` so Form does not render an empty settings row.
/// `ScrollViewReader` uses the stable ID for sidebar/deep-link navigation;
/// the frame preference lets the Settings shell keep its selection in sync
/// when the user scrolls manually.
struct SettingsSubsectionAnchor: View {
  static let coordinateSpaceName = "settings-subsection-scroll-content"

  let subsection: SettingsSubsection

  var body: some View {
    GeometryReader { proxy in
      Color.clear.preference(
        key: SettingsSubsectionAnchorFramePreferenceKey.self,
        value: [subsection: proxy.frame(in: .named(Self.coordinateSpaceName))]
      )
    }
    .frame(height: 0)
    .id(subsection.id)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

extension View {
  /// Attach to an actual header or content block, never a Section or Group
  /// that can expand into several form elements. Optional anchors allow shared
  /// sections to retain their existing layout outside the native Settings scene.
  @ViewBuilder
  func settingsSubsectionAnchor(_ subsection: SettingsSubsection?) -> some View {
    if let subsection {
      self
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .top) {
          SettingsSubsectionAnchor(subsection: subsection)
        }
    } else {
      self
    }
  }
}

/// Stable targets for individual controls. Keep these separate from subsection
/// IDs so existing sidebar routes and deep links retain their meaning.
enum SettingsControl: String, CaseIterable, Sendable {
  case studioMenuBarVisible
  case menuOnlyAtLaunch
  case appearanceMode
  case accentColor
  case interfaceTextScale
  case interfaceDensity
  case editorBodyFont
  case editorFontSize
  case editorLineSpacing
  case editorBodyWidth
  case editorSpellCheck
  case editorWarmPaperBackground
  case editorAutomaticPairing
  case editorLiveBlockPreviews
  case editorRealtimeAnalysis
  case rssBackgroundRefresh
  case rssMarkReadAtEnd
  case rssPrivateNetwork
  case rssAutomaticPruning
  case privacyMasking

  var id: String { "settings-control-\(rawValue)" }

  var subsection: SettingsSubsection {
    switch self {
    case .studioMenuBarVisible, .menuOnlyAtLaunch:
      return .appearanceBehavior
    case .appearanceMode, .accentColor, .interfaceTextScale, .interfaceDensity:
      return .appearanceTheme
    case .editorBodyFont, .editorFontSize, .editorLineSpacing, .editorBodyWidth:
      return .editorTypography
    case .editorSpellCheck, .editorWarmPaperBackground, .editorAutomaticPairing:
      return .editorAssistance
    case .editorLiveBlockPreviews, .editorRealtimeAnalysis:
      return .editorAutomation
    case .rssBackgroundRefresh: return .rssRefresh
    case .rssMarkReadAtEnd: return .rssReading
    case .rssPrivateNetwork: return .rssOfflineNetwork
    case .rssAutomaticPruning: return .rssCleanup
    case .privacyMasking: return .privacyMasking
    }
  }
}

extension View {
  /// Attach to the complete visible control row, including its label. This
  /// preserves the row's layout, native accessibility and hit testing.
  func settingsControlAnchor(_ control: SettingsControl) -> some View {
    self
      .id(control.id)
      .background {
        GeometryReader { proxy in
          Color.clear.preference(
            key: SettingsControlAnchorFramePreferenceKey.self,
            value: [control: proxy.frame(in: .named(SettingsSubsectionAnchor.coordinateSpaceName))]
          )
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
      }
  }
}

struct SettingsControlAnchorFramePreferenceKey: PreferenceKey {
  static let defaultValue: [SettingsControl: CGRect] = [:]

  static func reduce(
    value: inout [SettingsControl: CGRect],
    nextValue: () -> [SettingsControl: CGRect]
  ) {
    value.merge(nextValue(), uniquingKeysWith: { _, newest in newest })
  }
}

struct SettingsSubsectionAnchorFramePreferenceKey: PreferenceKey {
  static let defaultValue: [SettingsSubsection: CGRect] = [:]

  static func reduce(
    value: inout [SettingsSubsection: CGRect],
    nextValue: () -> [SettingsSubsection: CGRect]
  ) {
    value.merge(nextValue(), uniquingKeysWith: { _, newest in newest })
  }
}

enum SettingsSubsectionVisibilityPolicy {
  /// The active line is close to the top of the detail viewport. This keeps
  /// a section selected while its heading is visible, including a short final
  /// section that never reaches the exact top edge.
  static let activationLine: CGFloat = 16

  static func visibleSubsection(
    in tab: SettingsTab,
    anchorFrames: [SettingsSubsection: CGRect],
    isAtBottom: Bool = false
  ) -> SettingsSubsection? {
    let tabSubsections = SettingsSubsection.sections(for: tab)
    let anchors = tabSubsections.compactMap { subsection in
      anchorFrames[subsection].map { (subsection, $0.minY) }
    }
    guard !anchors.isEmpty else { return nil }

    if isAtBottom,
      let lastVisibleSubsection = tabSubsections.last(where: { anchorFrames[$0] != nil })
    {
      return lastVisibleSubsection
    }

    if let passedAnchor =
      anchors
      .filter({ $0.1 <= activationLine })
      .max(by: { $0.1 < $1.1 })
    {
      return passedAnchor.0
    }

    return anchors.min(by: { $0.1 < $1.1 })?.0
  }
}

struct SettingsSubsectionScrollRequest: Equatable, Identifiable {
  let id: UUID
  let subsection: SettingsSubsection
  let control: SettingsControl?

  init(
    subsection: SettingsSubsection,
    control: SettingsControl? = nil,
    id: UUID = UUID()
  ) {
    self.id = id
    self.subsection = subsection
    // A malformed request must never scroll a control on a different page.
    self.control = control?.subsection == subsection ? control : nil
  }
}
