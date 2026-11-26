import Foundation

/// Transient navigation state for the native Settings window.
///
/// Persisted tab restoration and search presentation deliberately remain
/// outside this value. This session only coordinates requests that detail
/// pages consume while the Settings view is on screen.
struct SettingsNavigationSession {
  struct RouteSelection: Equatable {
    /// The view must discard geometry recorded for the old page before the
    /// replacement page publishes its anchors.
    let clearsSubsectionAnchors: Bool

    /// Active navigation should remove a search cue. Native scrolling leaves
    /// the cue in place so it can remain visible while the result is shown.
    let dismissesSearchHighlight: Bool
  }

  private(set) var selectedRoute: SettingsRoute
  /// Distinguishes replacement pages even for A → B → A navigation.
  private(set) var detailPageID = UUID()
  private(set) var navigationDestination: SettingsDestination?
  private(set) var navigationRequestID: UUID
  private(set) var healthDestination: SettingsConfigurationHealthDestination?
  private(set) var healthNavigationRequestID: UUID
  private(set) var detailScrollRequest: SettingsSubsectionScrollRequest?
  private(set) var applyingDetailScrollRequestID: UUID?
  private(set) var appliedDetailScrollRequestID: UUID?
  private(set) var revealedDetailSubsectionRequestID: UUID?

  var needsDetailScroll: Bool {
    guard let request = detailScrollRequest else { return false }
    return request.id != applyingDetailScrollRequestID && request.id != appliedDetailScrollRequestID
  }

  init(
    selectedRoute: SettingsRoute,
    navigationDestination: SettingsDestination? = nil
  ) {
    self.selectedRoute = selectedRoute.canonical
    self.navigationDestination = navigationDestination
    navigationRequestID = UUID()
    healthDestination = nil
    healthNavigationRequestID = UUID()
    detailScrollRequest = SettingsSubsectionScrollRequest(
      subsection: selectedRoute.canonical.subsection)
  }

  mutating func selectSidebarRoute(_ route: SettingsRoute) -> RouteSelection {
    clearFocusedDestination()
    return selectRoute(route)
  }

  mutating func selectDestination(
    _ destination: SettingsDestination,
    healthDestination: SettingsConfigurationHealthDestination?,
    targetRoute: SettingsRoute? = nil
  ) -> RouteSelection {
    self.healthDestination = healthDestination
    healthNavigationRequestID = UUID()
    navigationDestination = destination
    navigationRequestID = UUID()
    return selectRoute(targetRoute ?? .destination(destination))
  }

  /// Invalidate detail-page focus requests after the sidebar takes control.
  /// New IDs ensure views can consume a cleared request even if a previous
  /// destination had the same payload.
  mutating func clearFocusedDestination() {
    healthDestination = nil
    healthNavigationRequestID = UUID()
    navigationDestination = nil
    navigationRequestID = UUID()
  }

  mutating func requestDetailScroll(
    to subsection: SettingsSubsection,
    control: SettingsControl? = nil,
    id: UUID = UUID()
  ) {
    let subsection = subsection.canonical
    guard subsection.tab == selectedRoute.tab else { return }
    detailScrollRequest = SettingsSubsectionScrollRequest(
      subsection: subsection, control: control, id: id
    )
    revealedDetailSubsectionRequestID = nil
    applyingDetailScrollRequestID = nil
    appliedDetailScrollRequestID = nil
  }

  /// Keep the requested selection while scrollTo is in flight. Intermediate
  /// anchor frames describe the previous viewport, especially during animation.
  mutating func beginDetailScroll(_ request: SettingsSubsectionScrollRequest) -> Bool {
    guard detailScrollRequest?.id == request.id, needsDetailScroll else { return false }
    applyingDetailScrollRequestID = request.id
    return true
  }

  @discardableResult
  mutating func completeDetailScroll(
    _ request: SettingsSubsectionScrollRequest,
    revealedSubsectionOnly: Bool = false
  ) -> Bool {
    guard detailScrollRequest?.id == request.id,
      applyingDetailScrollRequestID == request.id
    else { return false }
    applyingDetailScrollRequestID = nil
    if revealedSubsectionOnly && request.control != nil {
      revealedDetailSubsectionRequestID = request.id
    } else {
      appliedDetailScrollRequestID = request.id
    }
    return true
  }

  /// Records a native scroll observation without scheduling a compensating
  /// programmatic scroll.
  @discardableResult
  mutating func synchronizeManuallyScrolledSubsection(
    _ subsection: SettingsSubsection
  ) -> Bool {
    guard detailScrollRequest?.id == appliedDetailScrollRequestID,
      subsection.tab == selectedRoute.tab, subsection != selectedRoute.subsection
    else {
      return false
    }
    selectedRoute = .subsection(subsection)
    return true
  }

  private mutating func selectRoute(_ route: SettingsRoute) -> RouteSelection {
    let route = route.canonical
    let clearsSubsectionAnchors = selectedRoute.tab != route.tab
    if clearsSubsectionAnchors { detailPageID = UUID() }
    selectedRoute = route
    requestDetailScroll(to: route.subsection)
    return RouteSelection(
      clearsSubsectionAnchors: clearsSubsectionAnchors,
      dismissesSearchHighlight: true
    )
  }
}
