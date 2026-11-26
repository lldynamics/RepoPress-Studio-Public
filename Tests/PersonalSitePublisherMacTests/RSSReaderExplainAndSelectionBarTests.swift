import XCTest
@testable import PersonalSitePublisherMac

@MainActor
final class RSSReaderExplainAndSelectionBarTests: XCTestCase {
  func testExplainPromptBuilderFormatsSelectionWithAndWithoutTitle() {
    XCTAssertNil(
      RSSContextualExplainPromptBuilder.prompt(selectedText: "  \n ", articleTitle: "Title")
    )

    let untitled = RSSContextualExplainPromptBuilder.prompt(
      selectedText: "  Structured Concurrency\nTaskGroup ",
      articleTitle: "   "
    )
    XCTAssertEqual(untitled, "请解释以下选中内容：\n\n> Structured Concurrency\n> TaskGroup")

    let titled = RSSContextualExplainPromptBuilder.prompt(
      selectedText: "Actor isolation",
      articleTitle: " Swift 6 Notes "
    )
    XCTAssertEqual(
      titled,
      "请解释以下内容（来自《Swift 6 Notes》）：\n\n> Actor isolation"
    )
  }

  func testExplainPolicyReportsFailureTruthfullyWhenInspectorUnavailableOrOpenFails() {
    let missingActionResult = RSSArticleReaderExplainPolicy.execute(
      selectedText: "Sendable",
      articleTitle: "Article",
      commandAction: nil
    )
    XCTAssertEqual(
      missingActionResult.outcome,
      .failure("当前窗口无法打开 AI 助手")
    )

    let narrowWindowAction = AIChatWorkspaceCommandAction(
      isAvailable: false,
      unavailableReason: "扩大窗口后可使用详情栏",
      open: { _, _ in }
    )
    let unavailableResult = RSSArticleReaderExplainPolicy.execute(
      selectedText: "Sendable",
      articleTitle: "Article",
      commandAction: narrowWindowAction
    )
    XCTAssertEqual(
      unavailableResult.outcome,
      .failure("扩大窗口后可使用详情栏")
    )

    let failingOpenAction = AIChatWorkspaceCommandAction(
      isAvailable: true,
      unavailableReason: nil,
      open: { _, _ in },
      openGeneralPrompt: { _ in false }
    )
    let openFailedResult = RSSArticleReaderExplainPolicy.execute(
      selectedText: "Sendable",
      articleTitle: "Article",
      commandAction: failingOpenAction
    )
    XCTAssertEqual(openFailedResult.outcome, .failure("未能打开 AI 助手"))
  }

  func testExplainPolicyDeliversPromptWhenGeneralAssistantOpens() {
    var capturedPrompt: String?
    let action = AIChatWorkspaceCommandAction(
      isAvailable: true,
      unavailableReason: nil,
      open: { _, _ in XCTFail("Should not open draft-scoped AI workspace") },
      openGeneralPrompt: { prompt in
        capturedPrompt = prompt
        return true
      }
    )

    let result = RSSArticleReaderExplainPolicy.execute(
      selectedText: "Strict concurrency checking",
      articleTitle: "Concurrency",
      commandAction: action
    )

    XCTAssertEqual(
      capturedPrompt,
      "请解释以下内容（来自《Concurrency》）：\n\n> Strict concurrency checking"
    )
    XCTAssertEqual(result.outcome, .success("已填入 AI 助手"))
    XCTAssertTrue(result.announcement.contains("Strict concurrency"))
  }

  func testQuoteToDraftPolicyRespectsBusyWorkflow() {
    var started = false
    let busyOutcome = RSSArticleReaderExplainPolicy.quoteToDraft(workflowIsBusy: true) {
      started = true
    }
    XCTAssertFalse(started)
    XCTAssertTrue(busyOutcome.isFailure)

    let readyOutcome = RSSArticleReaderExplainPolicy.quoteToDraft(workflowIsBusy: false) {
      started = true
    }
    XCTAssertTrue(started)
    XCTAssertFalse(readyOutcome.isFailure)
    XCTAssertEqual(readyOutcome.feedbackMessage, "正在转引草稿…")
  }

  func testStorageManagementFeedbackStateKeepsSectionsIsolated() {
    var state = StorageManagementFeedbackState()
    state.setSuccess("资料库已清理", for: .knowledge)
    state.setError("RSS 错误", for: .rss)
    state.setSuccess("备份成功", for: .backup)

    XCTAssertEqual(state[.knowledge].message, "资料库已清理")
    XCTAssertNil(state[.knowledge].error)
    XCTAssertEqual(state[.rss].error, "RSS 错误")
    XCTAssertNil(state[.rss].message)
    XCTAssertEqual(state[.backup].message, "备份成功")
    XCTAssertEqual(state[.relocation], StorageManagementScopedMessage())

    state.setError("备份失败", for: .backup)
    XCTAssertNil(state[.backup].message)
    XCTAssertEqual(state[.backup].error, "备份失败")
    XCTAssertEqual(state[.knowledge].message, "资料库已清理")

    state.clear(.knowledge)
    XCTAssertEqual(state[.knowledge], StorageManagementScopedMessage())
  }
}
