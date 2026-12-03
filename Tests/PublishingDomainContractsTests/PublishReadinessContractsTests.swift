import Foundation
import PublishingDomainContracts
import XCTest

final class PublishReadinessContractsTests: XCTestCase {
  func testWorkspaceAreasAndNavigationItemsExposeStablePresentationIdentity() {
    let areas: [(WorkspaceArea, String, String)] = [
      (.writing, "writing", "square.and.pencil"),
      (.resources, "resources", "books.vertical"),
      (.site, "site", "globe"),
    ]
    XCTAssertEqual(WorkspaceArea.allCases, areas.map { $0.0 })
    for (area, id, icon) in areas {
      XCTAssertEqual(area.id, id)
      XCTAssertEqual(area.localizationKey, "workspace.area.\(id)")
      XCTAssertEqual(area.systemImage, icon)
    }
    XCTAssertEqual(WorkspaceNavigationItem(section: .sync).id, .sync)
  }

  func testBrowserWorkbenchFailureDescriptionRetainsPublicMessage() {
    let failure = BrowserWorkbenchFailure(status: 409, message: "The draft has changed.")
    XCTAssertEqual(failure.status, 409)
    XCTAssertEqual(failure.localizedDescription, "The draft has changed.")
  }

  func testGeneralDraftExportDocumentStoresFilenameAndMarkdown() {
    let document = GeneralDraftExportDocument(
      suggestedFilename: "hello-world.md",
      markdown: "# Hello\n"
    )
    XCTAssertEqual(document.suggestedFilename, "hello-world.md")
    XCTAssertEqual(document.markdown, "# Hello\n")
  }

  func testArticlePublishRepairRouteMapsTargetsToWorkspaceSections() {
    let attachmentID = UUID()
    let articleTargets: [PublishReadinessTarget] = [
      .body(query: "img"),
      .metadata(field: "title"),
      .images(attachmentID: attachmentID),
      .seo,
    ]
    for target in articleTargets {
      let route = ArticlePublishRepairRoutePolicy.route(for: target)
      XCTAssertEqual(route, .article(target))
      XCTAssertEqual(route.workspaceSection, .writing)
      XCTAssertTrue(route.keepsArticleContext)
    }

    let repositoryRoute = ArticlePublishRepairRoutePolicy.route(for: .repository)
    XCTAssertEqual(repositoryRoute, .repository)
    XCTAssertEqual(repositoryRoute.workspaceSection, .sync)
    XCTAssertFalse(repositoryRoute.keepsArticleContext)
  }
}
