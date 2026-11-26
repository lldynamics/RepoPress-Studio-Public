import Foundation
import XCTest

@testable import PublishingWorkbenchCore

final class ArticleProvenanceServiceTests: XCTestCase {
  private let service = ArticleProvenanceService()

  func testProvenanceCanRecoverFromManagedDisclosureWhenTagIsMissing() {
    let body = [
      ArticleProvenanceService.managedDisclosureStart,
      "> 创作说明：本文由作者与 AI 共同完成，选题、判断与最终内容由作者负责。",
      ArticleProvenanceService.managedDisclosureEnd,
      "",
      "正文",
    ].joined(separator: "\n")
    let draft = makeDraft(tags: ["产品"], body: body)

    XCTAssertEqual(service.provenance(for: draft), .hybrid)
  }

  func testExistingProvenanceTagsRemainReadable() {
    for provenance in ArticleProvenance.allCases {
      let tags = ["随笔"] + (provenance.tag.map { [$0] } ?? [])
      let draft = makeDraft(tags: tags, body: "原有正文")

      XCTAssertEqual(service.provenance(for: draft), provenance)
    }
  }

  func testTagTakesPrecedenceOverExistingManagedDisclosure() {
    let body = [
      ArticleProvenanceService.managedDisclosureStart,
      "> 创作说明：本文主要由 AI 生成，作者可能进行了整理或编辑，请读者自行核验关键信息。",
      ArticleProvenanceService.managedDisclosureEnd,
    ].joined(separator: "\n")
    let draft = makeDraft(tags: ["AI辅助"], body: body)

    XCTAssertEqual(service.provenance(for: draft), .aiAssisted)
  }

  func testUnmanagedOrIncompleteDisclosureDoesNotDeclareProvenance() {
    for body in [
      "> 创作说明：本文主要由 AI 生成，作者可能进行了整理或编辑，请读者自行核验关键信息。",
      ArticleProvenanceService.managedDisclosureStart
        + "\n> 创作说明：本文主要由 AI 生成，作者可能进行了整理或编辑，请读者自行核验关键信息。",
    ] {
      XCTAssertEqual(service.provenance(for: makeDraft(tags: ["随笔"], body: body)), .humanOriginal)
    }
  }

  private func makeDraft(tags: [String], body: String) -> ArticleDraft {
    ArticleDraft(
      siteProfileID: UUID(),
      title: "测试文章",
      slug: "test-article",
      tags: tags,
      bodyMarkdown: body
    )
  }
}
