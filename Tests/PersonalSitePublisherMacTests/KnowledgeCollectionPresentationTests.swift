import Foundation
import PublishingKnowledgeCore
import SwiftUI
import XCTest

@testable import PersonalSitePublisherMac

final class KnowledgeCollectionPresentationTests: XCTestCase {
  func testCollectionHeadersAndRuleRowsDescribeTheirFilter() {
    let kinds: [(KnowledgeSmartCollectionKind, String, String)] = [
      (.author, String(localized: "作者"), "person.2"), (.tag, String(localized: "标签"), "tag"),
      (.sourceDomain, String(localized: "来源域名"), "globe"),
      (.time, String(localized: "添加时间"), "calendar"),
      (.aiPermission, String(localized: "远程 AI 权限"), "sparkles"),
    ]
    XCTAssertEqual(Set(kinds.map { $0.0 }), Set(KnowledgeSmartCollectionKind.allCases))
    for (kind, name, image) in kinds {
      XCTAssertEqual(kind.localizedDisplayName, name)
      XCTAssertEqual(kind.systemImage, image)
    }

    let rules: [(KnowledgeSmartCollectionRule, String, String)] = [
      (.author("Lin"), "Lin", "person"), (.tag("macOS"), "macOS", "tag"),
      (.sourceDomain("example.org"), "example.org", "globe"),
      (.time(.today), String(localized: "今天添加"), "calendar"),
      (.time(.thisWeek), String(localized: "本周添加"), "calendar"),
      (.time(.thisMonth), String(localized: "本月添加"), "calendar"),
      (.time(.earlier), String(localized: "更早添加"), "calendar"),
      (.aiPermission(true), String(localized: "允许发送给远程 AI"), "sparkles"),
      (.aiPermission(false), String(localized: "禁止发送给远程 AI"), "sparkles.slash"),
    ]
    for (rule, name, image) in rules {
      XCTAssertEqual(rule.localizedDisplayName, name)
      XCTAssertEqual(rule.systemImage, image)
    }
    XCTAssertEqual(
      KnowledgeSmartCollectionMatchMode.all.localizedDisplayName, String(localized: "同时满足全部规则"))
    XCTAssertEqual(
      KnowledgeSmartCollectionMatchMode.any.localizedDisplayName, String(localized: "满足任一规则"))
  }

  func testReaderCanDistinguishPersonalSearchableAndCorePermissions() {
    let roles: [(KnowledgeCorpusRole, String, String, String)] = [
      (
        .personal, String(localized: "仅个人收藏"), String(localized: "仅个人"),
        String(localized: "仅在本机阅读和搜索，不发送给远程 AI。")
      ),
      (
        .aiSearchable, String(localized: "AI 可检索"), String(localized: "AI 可搜"),
        String(localized: "建立本地索引并允许 AI 在检索时引用。")
      ),
      (
        .core, String(localized: "核心语料"), String(localized: "核心语料"),
        String(localized: "固定为核心参考语料，AI 对话与推荐优先使用。")
      ),
    ]
    for (role, title, badge, detail) in roles {
      XCTAssertEqual(role.localizedDisplayName, title)
      XCTAssertEqual(role.localizedShortDisplayName, badge)
      XCTAssertEqual(role.localizedDetail, detail)
    }
  }

  func testDocumentDropCombinesOnlyNamespacedIDsAndIgnoresMalformedEntries() {
    let a = UUID()
    let b = UUID()
    let unrelated = UUID()
    let payload = KnowledgeDocumentDragPayload.encode([a, b])
    XCTAssertEqual(
      payload, "rp-knowledge-docs:" + [a.uuidString, b.uuidString].sorted().joined(separator: ","))
    XCTAssertEqual(
      KnowledgeDocumentDragPayload.decode([
        payload, "rp-knowledge-docs:bad," + a.uuidString, unrelated.uuidString,
        "other:" + unrelated.uuidString, "",
      ]), [a, b])
    XCTAssertTrue(
      KnowledgeDocumentDragPayload.decode([KnowledgeDocumentDragPayload.encode([])]).isEmpty)
  }
}

extension KnowledgeCollectionPresentationTests {
  @MainActor
  func testFolderNavigationSelectsNestedFolderAndRemembersDisclosureInItsPreferences() async throws
  {
    let suiteName = "KnowledgeNavigationTests." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = KnowledgeLibraryService(rootURL: root)
    let parent = try library.createFolder(name: "Reference")
    let child = try library.createFolder(
      name: "Research", parentID: parent.id, defaultCorpusRole: .core)
    let knowledge = KnowledgeStore(service: library, startsAutomaticServices: false)
    await knowledge.reload()
    var newRootRequests = 0
    let view = KnowledgeCollectionNavigationView(
      knowledge: knowledge,
      onCreateFolder: { id in
        XCTAssertNil(id)
        newRootRequests += 1
      },
      onRenameFolder: { _ in }, onDeleteFolder: { _ in },
      onCreateNoteInFolder: { _ in }, onImportIntoFolder: { _ in }
    ).defaultAppStorage(defaults)
    let ui = EditorAccessibilityFixture(view)
    defer { ui.tearDown() }

    let childLabel = "Research，0 条资料"
    try await ui.wait { ui.element(label: childLabel) != nil }
    try ui.press(label: childLabel)
    XCTAssertEqual(knowledge.folderScope, .folder(child.id))
    try ui.press(label: "收起文件夹 Reference")
    try await ui.wait { ui.element(label: childLabel) == nil }
    try ui.press(label: "展开文件夹 Reference")
    try await ui.wait { ui.element(label: childLabel) != nil }
    try ui.press(label: "新建顶层文件夹")
    XCTAssertEqual(newRootRequests, 1)
    try ui.press(label: "收起资料文件夹")
    try await ui.wait { ui.element(label: "展开资料文件夹") != nil }
    XCTAssertEqual(
      defaults.object(forKey: "knowledgeCollectionNavigationExpandedV3") as? Bool, false)
    XCTAssertEqual(knowledge.folderScope, .folder(child.id))
  }
}

extension KnowledgeCollectionPresentationTests {
  @MainActor
  func testSavingACollectionRequiresBothNameAndSelectedRule() async throws {
    let rule = KnowledgeSmartCollectionRule.tag("fieldwork")
    var saved: (String, [KnowledgeSmartCollectionRule], KnowledgeSmartCollectionMatchMode)?
    let ui = EditorAccessibilityFixture(
      KnowledgeSavedCollectionBuilderView(collections: [.init(rule: rule, documentCount: 2)]) {
        saved = ($0, $1, $2)
      })
    defer { ui.tearDown() }
    let save = "保存集合"
    XCTAssertEqual(ui.element(label: save)?.isAccessibilityEnabled(), false)
    try XCTUnwrap(ui.element(label: "智能集合名称")).enterText("Field notes")
    XCTAssertEqual(ui.element(label: save)?.isAccessibilityEnabled(), false)
    let check = try XCTUnwrap(ui.element(role: .checkBox))
    XCTAssertTrue(check.accessibilityPerformPress())
    try await ui.wait { ui.element(label: save)?.isAccessibilityEnabled() == true }
    try ui.press(label: save)
    XCTAssertEqual(saved?.0, "Field notes")
    XCTAssertEqual(saved?.1, [rule])
    XCTAssertEqual(saved?.2, .all)
  }
}
