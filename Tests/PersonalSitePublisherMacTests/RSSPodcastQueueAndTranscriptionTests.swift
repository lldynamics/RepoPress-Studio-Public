import Foundation
import PublishingKnowledgeCore
import XCTest

@testable import PersonalSitePublisherMac

@MainActor
final class RSSPodcastQueueAndTranscriptionTests: XCTestCase {
  func testUpNextQueueOperationsAndPersistence() throws {
    let suiteName = "RSSPodcastQueueTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let controller = RSSAudioEnclosurePlaybackController(progressDefaults: defaults)
    let first = RSSPodcastQueuedEpisode(
      enclosure: RSSArticleEnclosure(
        url: try XCTUnwrap(URL(string: "https://example.com/ep1.mp3")),
        durationSeconds: 600,
        kind: .audio
      ),
      articleTitle: "Episode 1"
    )
    let second = RSSPodcastQueuedEpisode(
      enclosure: RSSArticleEnclosure(
        url: try XCTUnwrap(URL(string: "https://example.com/ep2.mp3")),
        durationSeconds: 900,
        kind: .audio
      ),
      articleTitle: "Episode 2"
    )

    controller.enqueueLast(first)
    controller.enqueueNext(second)
    XCTAssertEqual(controller.upNextQueue.map(\.articleTitle), ["Episode 2", "Episode 1"])

    controller.moveUpNext(fromIndex: 1, toIndex: 0)
    XCTAssertEqual(controller.upNextQueue.map(\.articleTitle), ["Episode 1", "Episode 2"])

    let reloaded = RSSAudioEnclosurePlaybackController(progressDefaults: defaults)
    XCTAssertEqual(reloaded.upNextQueue.map(\.articleTitle), ["Episode 1", "Episode 2"])

    controller.removeFromUpNext(id: first.id)
    XCTAssertEqual(controller.upNextQueue.map(\.articleTitle), ["Episode 2"])

    controller.clearUpNextQueue()
    XCTAssertTrue(controller.upNextQueue.isEmpty)
  }

  func testTranscriptSegmentGroupingAndMarkdownFormatting() {
    let grouped = RSSPodcastTranscriptionService.groupRawTriples(
      [
        (start: 0.0, duration: 1.0, text: "Hello"),
        (start: 1.2, duration: 0.8, text: "world"),
        (start: 25.0, duration: 1.5, text: "Next"),
        (start: 26.5, duration: 1.0, text: "segment"),
      ],
      windowSeconds: 20
    )
    XCTAssertEqual(grouped.count, 2)
    XCTAssertEqual(grouped[0].text, "Hello world")
    XCTAssertEqual(grouped[1].startSeconds, 25.0)
    XCTAssertEqual(grouped[1].text, "Next segment")

    let result = RSSPodcastTranscriptResult(
      episodeTitle: "Episode 42",
      localeIdentifier: "en_US",
      segments: grouped,
      fullText: "Hello world Next segment"
    )
    let markdown = result.formattedMarkdown()
    XCTAssertTrue(markdown.contains("## Episode 42"))
    XCTAssertTrue(markdown.contains("**[00:00]** Hello world"))
    XCTAssertTrue(markdown.contains("**[00:25]** Next segment"))
  }

  func testTranscriptionRejectsRemoteURLWithoutLocalFile() async {
    guard let remoteURL = URL(string: "https://example.com/podcast.mp3") else {
      XCTFail("Expected valid URL")
      return
    }
    do {
      _ = try await RSSPodcastTranscriptionService.transcribeLocalAudio(
        at: remoteURL,
        episodeTitle: "Remote"
      )
      XCTFail("Expected localAudioRequired error")
    } catch let error as RSSPodcastTranscriptionError {
      XCTAssertEqual(error, .localAudioRequired)
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }
}
