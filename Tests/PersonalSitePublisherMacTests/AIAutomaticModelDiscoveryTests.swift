import AppKit
import PublishingAICore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class AIAutomaticModelDiscoveryTests: XCTestCase {
  func testReadinessArrivingInEitherOrderStartsExactlyOneRequest() async throws {
    for credentialFirst in [true, false] {
      let fixture = DiscoveryFixture()
      let window = mount(fixture)
      defer {
        window.contentView = nil
        window.close()
      }
      fixture.queueIntent()
      try await settle()
      XCTAssertEqual(fixture.requestCount, 0)
      if credentialFirst { fixture.hasCredential = true } else { fixture.authorized = true }
      try await settle()
      XCTAssertEqual(fixture.requestCount, 0)
      if credentialFirst { fixture.authorized = true } else { fixture.hasCredential = true }
      try await settle()
      XCTAssertEqual(fixture.requestCount, 1)
      fixture.hasCredential = true
      fixture.authorized = true
      try await settle()
      XCTAssertEqual(fixture.requestCount, 1)
    }
  }

  func testMountAndModelChangesDoNotRequestButANewExplicitIntentDoes() async throws {
    let fixture = DiscoveryFixture()
    fixture.hasCredential = true
    fixture.authorized = true
    let window = mount(fixture)
    defer {
      window.contentView = nil
      window.close()
    }
    try await settle()
    XCTAssertEqual(fixture.requestCount, 0)
    fixture.queueIntent()
    try await settle()
    XCTAssertEqual(fixture.requestCount, 1)
    fixture.config.model = "another-synthetic-model"
    try await settle()
    XCTAssertEqual(fixture.requestCount, 1)
    fixture.queueIntent()
    try await settle()
    XCTAssertEqual(fixture.requestCount, 2)
  }

  func testFailedRequestDoesNotAutomaticallyRepeat() async throws {
    let fixture = DiscoveryFixture()
    fixture.hasCredential = true
    fixture.authorized = true
    fixture.shouldFail = true
    let window = mount(fixture)
    defer {
      window.contentView = nil
      window.close()
    }
    fixture.queueIntent()
    try await settle()
    fixture.authorized = true
    fixture.hasCredential = true
    try await settle()
    XCTAssertEqual(fixture.requestCount, 1)
    fixture.queueIntent()
    try await settle()
    XCTAssertEqual(fixture.requestCount, 2)
  }

  func testDestinationChangeCannotReplayAnOldIntent() async throws {
    let fixture = DiscoveryFixture()
    let window = mount(fixture)
    defer {
      window.contentView = nil
      window.close()
    }
    fixture.queueIntent()
    fixture.config.baseURL = "https://second.example.com/v1"
    fixture.hasCredential = true
    fixture.authorized = true
    try await settle()
    XCTAssertEqual(fixture.requestCount, 0)
    fixture.queueIntent()
    try await settle()
    XCTAssertEqual(fixture.requestCount, 1)
  }

  func testRevocationCancelsInFlightDiscoveryWithoutAutomaticRetry() async throws {
    let fixture = DiscoveryFixture()
    fixture.hasCredential = true
    fixture.authorized = true
    fixture.delay = .seconds(2)
    let window = mount(fixture)
    defer {
      window.contentView = nil
      window.close()
    }
    fixture.queueIntent()
    try await settle()
    XCTAssertEqual(fixture.requestCount, 1)
    fixture.authorized = false
    try await settle()
    XCTAssertEqual(fixture.cancelledCount, 1)
    fixture.authorized = true
    try await settle()
    XCTAssertEqual(fixture.requestCount, 1)
  }

  func testLoopbackModelListNeedsNoRemoteConsentOrCredential() async throws {
    let fixture = DiscoveryFixture()
    fixture.config = AIProviderConfig(
      preset: .local, baseURL: "http://127.0.0.1:11434/v1", model: "synthetic-local",
      requiresAPIKey: false)
    let window = mount(fixture)
    defer {
      window.contentView = nil
      window.close()
    }
    fixture.queueIntent()
    try await settle()
    XCTAssertEqual(fixture.requestCount, 1)
    XCTAssertFalse(fixture.hasCredential)
    XCTAssertFalse(fixture.authorized)
  }

  private func settle() async throws {
    for _ in 0..<4 { try await Task.sleep(for: .milliseconds(50)) }
  }

  private func mount(_ fixture: DiscoveryFixture) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 720),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: DiscoveryHarness(fixture: fixture))
    window.layoutIfNeeded()
    window.displayIfNeeded()
    return window
  }
}

@MainActor
private final class DiscoveryFixture: ObservableObject {
  let connectionID = UUID()
  @Published var hasCredential = false
  @Published var authorized = false
  @Published var intent: AIAutomaticModelDiscoveryIntent?
  @Published var config = AIProviderConfig(
    preset: .custom, baseURL: "https://api.example.com/v1", model: "synthetic-model",
    requiresAPIKey: true)
  var requestCount = 0
  var cancelledCount = 0
  var shouldFail = false
  var delay: Duration = .milliseconds(10)

  var canDiscover: Bool {
    (!config.requiresAPIKey || hasCredential) && (config.isLocalEndpoint || authorized)
  }

  func queueIntent() {
    intent = .init(connectionID: connectionID, config: config)
  }

  func discover() async throws -> [AIModelDescriptor] {
    XCTAssertTrue(canDiscover, "A synthetic request must never bypass readiness")
    requestCount += 1
    do { try await Task.sleep(for: delay) } catch {
      cancelledCount += 1
      throw error
    }
    if shouldFail { throw SyntheticFailure.unavailable }
    return [.init(id: "synthetic-model")]
  }

  private enum SyntheticFailure: Error { case unavailable }
}

private struct DiscoveryHarness: View {
  @ObservedObject var fixture: DiscoveryFixture

  var body: some View {
    Form {
      AIProviderSection(
        presetBinding: $fixture.config.preset, presetDisplayName: "Synthetic",
        baseURL: $fixture.config.baseURL, baseURLDisplayValue: fixture.config.baseURL,
        model: $fixture.config.model, modelDisplayValue: fixture.config.model,
        requiresAPIKeyBinding: $fixture.config.requiresAPIKey, requiresAPIKeyDisplayValue: "On",
        connectionProfileID: fixture.connectionID,
        discoverModels: { _, _ in try await fixture.discover() },
        modelDiscoveryAuthorizationMessage: fixture.canDiscover ? nil : "Synthetic blocked state",
        modelDiscoveryAccessState: .init(
          hasCredential: fixture.hasCredential, hasCredentialFailure: false,
          isAuthorized: fixture.config.isLocalEndpoint || fixture.authorized,
          storageMode: "synthetic"),
        automaticDiscoveryIntent: fixture.intent, restorePresetDefaults: {},
        credentials: { EmptyView() }, authorization: { EmptyView() })
    }
    .formStyle(.grouped)
    .frame(width: 640, height: 720)
  }
}
