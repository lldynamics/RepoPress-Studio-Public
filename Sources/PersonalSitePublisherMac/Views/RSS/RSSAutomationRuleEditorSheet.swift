import Foundation
import PublishingKnowledgeCore
import SwiftUI

struct RSSAutomationRuleEditorSheet: View {
  @ObservedObject var store: RSSReaderStore
  @Environment(\.dismiss) private var dismiss
  @State private var editingRuleID: UUID?
  @State private var name = ""
  @State private var isEnabled = true
  @State private var selectedFeedID: UUID?
  @State private var matchField: RSSAutomationRule.MatchField = .title
  @State private var matchMode: RSSAutomationRule.MatchMode = .contains
  @State private var pattern = ""
  @State private var actionKind: RSSAutomationRule.ActionKind = .star
  @State private var actionTag = ""
  @State private var feedbackMessage: String?
  @State private var feedbackIsError = false
  @State private var isApplyingRules = false
  @State private var ruleSearchText = ""

  private var filteredRules: [RSSAutomationRule] {
    let query = ruleSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return store.automationRules }
    return store.automationRules.filter { rule in
      rule.name.localizedCaseInsensitiveContains(query)
        || rule.pattern.localizedCaseInsensitiveContains(query)
        || (rule.actionTag?.localizedCaseInsensitiveContains(query) == true)
    }
  }

  private var regexErrorMessage: String? {
    Self.regexValidationMessage(pattern: pattern, mode: matchMode)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
      HStack {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text("RSS 自动化规则")
            .font(.workbenchHeadline)
          Text("在新文章拉取入库或手动应用时自动标星、标已读、打标签或发送通知。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
        Spacer()
        Button("对现有文章运行") {
          runRulesNow()
        }
        .buttonStyle(.bordered)
        .disabled(store.automationRules.isEmpty || isApplyingRules)
        .accessibilityIdentifier("rss-automation-run-now")
      }

      HStack(alignment: .top, spacing: WorkbenchSpacing.card) {
        ruleListPane
        ruleFormPane
      }

      if let feedbackMessage {
        AccessibleStatusMessage(
          message: feedbackMessage,
          severity: feedbackIsError ? .error : .success
        )
      }

      HStack {
        Spacer()
        Button("完成") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("rss-automation-done")
      }
    }
    .padding(WorkbenchSpacing.spacious)
    .frame(minWidth: 740, minHeight: 500)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-automation-rule-editor-sheet")
  }

  private var ruleListPane: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Text("规则列表（\(store.automationRules.count)）")
          .font(.workbenchBody)
        Spacer()
        Button("新建规则", systemImage: "plus") {
          resetForm()
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("rss-automation-new")
      }

      if !store.automationRules.isEmpty {
        HStack(spacing: WorkbenchSpacing.icon) {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.workbenchSecondary)
          TextField(String(localized: "筛选规则名称或匹配词"), text: $ruleSearchText)
            .textFieldStyle(.plain)
            .font(.workbenchMetadata)
            .accessibilityLabel("筛选自动化规则")
            .accessibilityIdentifier("rss-automation-search")
          if !ruleSearchText.isEmpty {
            Button {
              ruleSearchText = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.workbenchSecondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("清空规则筛选")
            .accessibilityIdentifier("rss-automation-search-clear")
          }
        }
        .padding(.horizontal, WorkbenchSpacing.control)
        .padding(.vertical, WorkbenchSpacing.tight)
        .background(
          WorkbenchBackgroundStyle.control,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
      }

      List {
        if store.automationRules.isEmpty {
          Text("还没有自动化规则。可在右侧新建规则以自动过滤或整理新文章。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        } else if filteredRules.isEmpty {
          Text("未找到匹配的自动化规则。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        } else {
          ForEach(filteredRules) { rule in
            HStack(spacing: WorkbenchSpacing.control) {
              Toggle(
                isOn: Binding(
                  get: { rule.isEnabled },
                  set: { enabled in
                    var updated = rule
                    updated.isEnabled = enabled
                    saveRule(updated)
                  }
                )
              ) {
                VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
                  Text(rule.name)
                    .font(.workbenchBody)
                    .lineLimit(1)
                  Text(Self.ruleSummary(for: rule))
                    .font(.workbenchMetadata)
                    .foregroundStyle(.workbenchSecondary)
                    .lineLimit(2)
                }
              }
              .toggleStyle(.switch)
              .accessibilityIdentifier("rss-automation-toggle-\(rule.id.uuidString)")

              Button("编辑") {
                loadRule(rule)
              }
              .buttonStyle(.borderless)
              .accessibilityIdentifier("rss-automation-edit-\(rule.id.uuidString)")

              Button("删除", systemImage: "trash", role: .destructive) {
                deleteRule(id: rule.id)
              }
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
              .accessibilityLabel("删除规则 \(rule.name)")
              .accessibilityIdentifier("rss-automation-delete-\(rule.id.uuidString)")
            }
          }
        }
      }
      .listStyle(.bordered)
    }
    .frame(minWidth: 290)
  }

  private var ruleFormPane: some View {
    Form {
      Section(editingRuleID == nil ? "添加规则" : "编辑规则") {
        TextField(String(localized: "规则名称"), text: $name)
          .accessibilityLabel("自动化规则名称")
          .accessibilityIdentifier("rss-automation-name")

        Toggle("启用此规则", isOn: $isEnabled)
          .accessibilityIdentifier("rss-automation-enabled")

        Picker("适用订阅", selection: $selectedFeedID) {
          Text("全部订阅").tag(UUID?.none)
          ForEach(store.feeds) { feed in
            Text(feed.displayTitle).tag(Optional(feed.id))
          }
        }
        .accessibilityIdentifier("rss-automation-feed")

        Picker("匹配字段", selection: $matchField) {
          ForEach(RSSAutomationRule.MatchField.allCases, id: \.self) { field in
            Text(Self.fieldTitle(field)).tag(field)
          }
        }
        .accessibilityIdentifier("rss-automation-field")

        Picker("匹配方式", selection: $matchMode) {
          ForEach(RSSAutomationRule.MatchMode.allCases, id: \.self) { mode in
            Text(Self.modeTitle(mode)).tag(mode)
          }
        }
        .accessibilityIdentifier("rss-automation-mode")

        TextField(String(localized: "匹配内容或正则表达式"), text: $pattern)
          .accessibilityLabel("规则匹配内容")
          .accessibilityIdentifier("rss-automation-pattern")

        if let regexErrorMessage {
          Label(regexErrorMessage, systemImage: "exclamationmark.triangle")
            .font(.workbenchMetadata)
            .foregroundStyle(WorkbenchTheme.risk)
            .accessibilityIdentifier("rss-automation-regex-error")
        }

        Picker("触发动作", selection: $actionKind) {
          ForEach(RSSAutomationRule.ActionKind.allCases, id: \.self) { action in
            Text(Self.actionTitle(action)).tag(action)
          }
        }
        .accessibilityIdentifier("rss-automation-action")

        if actionKind == .addTag {
          TextField(String(localized: "自动添加的标签名称"), text: $actionTag)
            .accessibilityLabel("自动化规则添加的标签")
            .accessibilityIdentifier("rss-automation-tag")
        }

        HStack {
          Spacer()
          if editingRuleID != nil {
            Button("取消编辑") { resetForm() }
              .accessibilityIdentifier("rss-automation-cancel-edit")
          }
          Button(editingRuleID == nil ? "添加规则" : "更新规则") {
            let rule = RSSAutomationRule(
              id: editingRuleID ?? UUID(),
              name: name,
              isEnabled: isEnabled,
              targetFeedIDs: selectedFeedID.map { [$0] } ?? [],
              matchField: matchField,
              matchMode: matchMode,
              pattern: pattern,
              actionKind: actionKind,
              actionTag: actionKind == .addTag ? actionTag : nil
            )
            saveRule(rule)
            resetForm()
          }
          .workbenchProminentActionStyle()
          .disabled(
            pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              || regexErrorMessage != nil
              || (actionKind == .addTag
                && actionTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          )
          .accessibilityIdentifier("rss-automation-submit")
        }
      }
    }
    .formStyle(.grouped)
  }

  private func loadRule(_ rule: RSSAutomationRule) {
    editingRuleID = rule.id
    name = rule.name
    isEnabled = rule.isEnabled
    selectedFeedID = rule.targetFeedIDs.first
    matchField = rule.matchField
    matchMode = rule.matchMode
    pattern = rule.pattern
    actionKind = rule.actionKind
    actionTag = rule.actionTag ?? ""
  }

  private func resetForm() {
    editingRuleID = nil
    name = ""
    isEnabled = true
    selectedFeedID = nil
    matchField = .title
    matchMode = .contains
    pattern = ""
    actionKind = .star
    actionTag = ""
  }

  private func saveRule(_ rule: RSSAutomationRule) {
    do {
      try store.upsertAutomationRule(rule)
      feedbackMessage = String(localized: "自动化规则已保存。")
      feedbackIsError = false
    } catch {
      feedbackMessage = error.localizedDescription
      feedbackIsError = true
    }
  }

  private func deleteRule(id: UUID) {
    do {
      try store.deleteAutomationRule(id: id)
      if editingRuleID == id { resetForm() }
      feedbackMessage = String(localized: "规则已删除。")
      feedbackIsError = false
    } catch {
      feedbackMessage = error.localizedDescription
      feedbackIsError = true
    }
  }

  private func runRulesNow() {
    guard !isApplyingRules else { return }
    isApplyingRules = true
    Task { @MainActor in
      defer { isApplyingRules = false }
      do {
        let modified = try await store.applyAutomationRulesToExistingArticles()
        feedbackMessage =
          store.statusMessage
          ?? (modified == 0
            ? String(localized: "现有文章未命中启用的规则。")
            : String(localized: "已对 \(modified) 篇文章应用自动化规则。"))
        feedbackIsError = false
      } catch {
        feedbackMessage = error.localizedDescription
        feedbackIsError = true
      }
    }
  }

  static func fieldTitle(_ field: RSSAutomationRule.MatchField) -> String {
    switch field {
    case .title: String(localized: "标题")
    case .body: String(localized: "正文与摘要")
    case .author: String(localized: "作者")
    case .tag: String(localized: "文章标签")
    case .feedTitle: String(localized: "订阅名称")
    }
  }

  static func modeTitle(_ mode: RSSAutomationRule.MatchMode) -> String {
    switch mode {
    case .contains: String(localized: "包含")
    case .notContains: String(localized: "不包含")
    case .regex: String(localized: "正则匹配")
    case .equals: String(localized: "完全相等")
    }
  }

  static func actionTitle(_ action: RSSAutomationRule.ActionKind) -> String {
    switch action {
    case .markRead: String(localized: "自动标记为已读")
    case .star: String(localized: "自动加入稍后阅读")
    case .addTag: String(localized: "自动添加标签")
    case .notify: String(localized: "触发重要文章通知")
    }
  }

  static func ruleSummary(for rule: RSSAutomationRule) -> String {
    let condition = "\(fieldTitle(rule.matchField)) \(modeTitle(rule.matchMode)) “\(rule.pattern)”"
    if rule.actionKind == .addTag, let tag = rule.actionTag {
      return "\(condition) → \(actionTitle(rule.actionKind))（\(tag)）"
    }
    return "\(condition) → \(actionTitle(rule.actionKind))"
  }

  static func regexValidationMessage(
    pattern: String,
    mode: RSSAutomationRule.MatchMode
  ) -> String? {
    guard mode == .regex else { return nil }
    let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    do {
      _ = try NSRegularExpression(pattern: trimmed)
      return nil
    } catch {
      return String(localized: "正则表达式语法无效，请检查括号或转义字符。")
    }
  }
}
