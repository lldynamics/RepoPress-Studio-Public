import Foundation
import PublishingKnowledgeCore
import XCTest

final class RSSPodcastChapterParserTests: XCTestCase {
  func testParsesPodcasting2JSONChapters() throws {
    let json = """
      {
        "version": "1.2.0",
        "chapters": [
          { "startTime": 120, "title": "Deep Dive", "url": "https://example.com/deep" },
          { "startTime": 0, "title": "Introduction" },
          { "startTime": 120, "title": "Duplicate Timestamp" }
        ]
      }
      """
    let chapters = RSSPodcastChapterParser.parseJSONChapters(Data(json.utf8))
    XCTAssertEqual(chapters.count, 2)
    XCTAssertEqual(chapters[0].startSeconds, 0)
    XCTAssertEqual(chapters[0].title, "Introduction")
    XCTAssertEqual(chapters[1].startSeconds, 120)
    XCTAssertEqual(chapters[1].title, "Deep Dive")
    XCTAssertEqual(chapters[1].url?.absoluteString, "https://example.com/deep")
  }

  func testParsesPodloveSimpleChaptersXML() {
    let xml = """
      <psc:chapters version="1.2">
        <psc:chapter start="00:00:00" title="Opening" />
        <psc:chapter start="00:15:30.500" title="Main Topic &amp; Notes" href="https://example.com" />
      </psc:chapters>
      """
    let chapters = RSSPodcastChapterParser.parsePodloveXML(xml)
    XCTAssertEqual(chapters.count, 2)
    XCTAssertEqual(chapters[0].title, "Opening")
    XCTAssertEqual(chapters[1].startSeconds, 930.5, accuracy: 0.001)
    XCTAssertEqual(chapters[1].title, "Main Topic & Notes")
  }

  func testParsesShownotesHTMLAndPlainTextTimestamps() {
    let html = """
      <p>00:00 Intro &amp; Setup</p>
      <p>[12:34] - Architecture Discussion</p>
      <ul><li>(1:05:20) Q&amp;A Wrap-up</li></ul>
      <p>Not a timestamp line 99:99 invalid</p>
      """
    let chapters = RSSPodcastChapterParser.parseShownotes(html)
    XCTAssertEqual(chapters.count, 3)
    XCTAssertEqual(chapters[0].startSeconds, 0)
    XCTAssertEqual(chapters[0].title, "Intro & Setup")
    XCTAssertEqual(chapters[1].startSeconds, 12 * 60 + 34)
    XCTAssertEqual(chapters[1].title, "Architecture Discussion")
    XCTAssertEqual(chapters[2].startSeconds, 3600 + 5 * 60 + 20)
    XCTAssertEqual(chapters[2].title, "Q&A Wrap-up")
  }
}
