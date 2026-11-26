import AppKit
import Foundation
import PublishingKnowledgeCore
import SwiftUI
import Testing

@testable import PersonalSitePublisherMac

@Suite @MainActor
struct RSSFullTextFailurePresentationTests {
  @Test func networkRecoveryUsesTheTypedFailureRatherThanMessageText() {
    let denied = RSSFullTextFailurePresentation(error: RSSReaderError.privateNetworkAccessDenied)
    #expect(denied.isNetworkAccessDenied)
    #expect(denied.recoveryDestination == .rssNetwork)
    let sameText = RSSFullTextFailurePresentation(message: denied.message)
    #expect(!sameText.isNetworkAccessDenied)
    #expect(sameText.recoveryDestination == nil)
    let other = RSSFullTextFailurePresentation(error: RSSReaderError.httpStatus(403))
    #expect(other.recoveryDestination == nil)
    #expect(!RSSFeedClient().allowsPrivateNetworkAccess)
  }

  @Test func deniedFullTextRequestRetainsItsRecoveryAction() async throws {
    let state = RSSReaderPresentationState()
    // Rejected syntactically before DNS/transport. No store, real data or server is used.
    guard let link = URL(string: "http://127.0.0.1/synthetic-article") else {
      Issue.record("Expected valid synthetic URL")
      return
    }
    let article = RSSArticle(
      id: "synthetic-network-denied-\(UUID().uuidString)", feedID: UUID(),
      title: "Synthetic article",
      link: link,
      summaryHTML: "<p>Synthetic summary</p>"
    )
    await state.fetchFullText(for: article)
    let failure = try #require(state.fullTextError(for: article.id))
    #expect(failure.recoveryDestination == .rssNetwork)
    #expect(!state.isFetchingFullText(for: article.id))
    #expect(state.fullTextError(for: "different-article") == nil)
  }

  @Test func networkDestinationSelectsTheNetworkSubsection() throws {
    let destination = SettingsDestination.rssNetwork
    #expect(destination.id == "rss.network")
    #expect(SettingsDestination(requestedID: destination.id) == destination)
    let target = try #require(
      SettingsNavigationTarget.requestedID(
        destination.id, shouldOpenAIKeyConnection: { false }
      ))
    #expect(target.destination == destination)
    #expect(target.route == .subsection(.rssOfflineNetwork))
    #expect(target.route.tab == .rss)
  }

  @Test func recoveryBannerRendersAtNarrowAndWideWidths() throws {
    for width in [280.0, 760.0] {
      let banner = RSSFullTextFailureBanner(
        failure: RSSFullTextFailurePresentation(error: RSSReaderError.privateNetworkAccessDenied),
        onRetry: {}, onOpenOriginal: {}, onOpenNetworkSettings: {}
      ).frame(width: width)
        .environment(\.colorScheme, .light)
        .background(Color.white)
      let renderer = ImageRenderer(content: banner)
      renderer.scale = 1
      let image = try #require(renderer.cgImage)
      if let output = ProcessInfo.processInfo.environment["REPOPRESS_UI_SNAPSHOT_DIRECTORY"] {
        let data = try #require(
          NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(
          to: URL(fileURLWithPath: output).appendingPathComponent("rss-failure-\(Int(width)).png"))
      }
      #expect(image.width == Int(width))
      #expect(image.height > 60)
      #expect(image.height < 300)
    }
  }
}
