import PublishingWorkbenchCore
import SwiftUI

struct AIPublishingTemplateLibraryView: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let draft: ArticleDraft
  let selectedText: String
  let availabilityForAction: (AIPublishingActionKind) -> AIPublishingActionAvailabilityPresentation
  let onPerformAction: (AIPublishingActionKind) -> Void
  let onUsePrompt: (AIPublishingQuickPrompt) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var selectedScope = AIPublishingPromptLibraryScope.all
  @State private var searchText = ""

  private var snapshot: AIPublishingPromptLibrarySnapshot {
    AIPublishingPromptLibraryService.snapshot(
      selectedScope: selectedScope,
      searchText: searchText,
      selectedText: selectedText,
      draft: draft
    )
  }

  private var workflowGuides: [AIPublishingWorkflowGuide] {
    snapshot.recommendedWorkflowGuides + snapshot.workflowGuides
  }

  private var promptSections: [AIPublishingQuickPromptSection] {
    let defaults = Set(AIPublishingDefaultCapability.defaultQuickPrompts)
    return snapshot.promptSections.compactMap { section in
      let prompts = section.prompts.filter { !defaults.contains($0) }
      guard !prompts.isEmpty else { return nil }
      return AIPublishingQuickPromptSection(group: section.group, prompts: prompts)
    }
  }

  private var actionSections: [AIPublishingEditorActionSection] {
    let defaults = Set(AIPublishingDefaultCapability.defaultActionKinds)
    let visibleSections = snapshot.spotlightActionSections + snapshot.editorActionSections
    return AIPublishingQuickPromptGroup.allCases.compactMap { group in
      var seen = Set<AIPublishingActionKind>()
      let actions =
        visibleSections
        .filter { $0.group == group }
        .flatMap(\.actions)
        .filter { !defaults.contains($0) && seen.insert($0).inserted }
      guard !actions.isEmpty else { return nil }
      return AIPublishingEditorActionSection(group: group, actions: actions)
    }
  }

  private var hasVisibleContent: Bool {
    !workflowGuides.isEmpty || !promptSections.isEmpty || !actionSections.isEmpty
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      searchField
      scopePicker
      Divider()

      if hasVisibleContent {
        templateList
      } else {
        VStack(spacing: WorkbenchSpacing.control) {
          EmptyStateView(
            title: "没有匹配的模板或动作",
            message: "尝试更换关键词，或切换回全部模板范围。",
            systemImage: "magnifyingglass",
            density: .compactPane
          )
          if selectedScope != .all || !searchText.isEmpty {
            Button("重置搜索与范围") {
              searchText = ""
              selectedScope = .all
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("ai-template-library-reset")
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(minWidth: 760, idealWidth: 860, minHeight: 560, idealHeight: 680)
    .onExitCommand { dismiss() }
    .accessibilityIdentifier("ai-template-library")
  }

  private var searchField: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)
      TextField("搜索动作、提示或工作流", text: $searchText)
        .textFieldStyle(.plain)
        .accessibilityLabel("搜索动作、提示或工作流")
        .accessibilityIdentifier("ai-template-library-search")
      if !searchText.isEmpty {
        Button {
          searchText = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .accessibilityLabel("清除搜索")
      }
    }
    .padding(WorkbenchSpacing.card)
    .background(.quaternary, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
    .padding(.horizontal, WorkbenchSpacing.page)
    .padding(.top, WorkbenchSpacing.card)
  }

  private var header: some View {
    HStack(alignment: .top, spacing: 14) {
      Image(systemName: "sparkles.rectangle.stack")
        .font(.workbenchTitle2)
        .foregroundStyle(workbenchAccentColor)
        .frame(width: 34, height: 34)
        .background(
          workbenchAccentColor.opacity(WorkbenchOpacity.selectionBackground),
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 4) {
        Text("AI 模板库")
          .font(.workbenchTitle2.weight(.semibold))
        Text("默认入口只保留 8 个高频能力；其他动作、快捷提示和工作流可在这里搜索。")
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      }

      Spacer(minLength: 16)

      Button("完成") {
        dismiss()
      }
      .keyboardShortcut(.cancelAction)
      .accessibilityIdentifier("ai-template-library-close")
    }
    .padding(WorkbenchSpacing.page)
  }

  private var scopePicker: some View {
    Picker("模板范围", selection: $selectedScope) {
      ForEach(AIPublishingPromptLibraryScope.allCases) { scope in
        Label(scope.localizedDisplayName, systemImage: scope.systemImage)
          .tag(scope)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .padding(.horizontal, WorkbenchSpacing.page)
    .padding(.vertical, WorkbenchSpacing.card)
    .accessibilityLabel("模板范围")
    .accessibilityIdentifier("ai-template-library-scope")
  }

  private var templateList: some View {
    List {
      if !workflowGuides.isEmpty {
        Section {
          ForEach(workflowGuides) { guide in
            workflowRow(guide)
          }
        } header: {
          librarySectionHeader("工作流模板", count: workflowGuides.count)
        }
      }

      ForEach(promptSections, id: \.templateLibraryPromptSectionID) { section in
        Section {
          ForEach(section.prompts) { prompt in
            Button {
              onUsePrompt(prompt)
              dismiss()
            } label: {
              libraryRow(
                title: prompt.localizedDisplayName,
                detail: section.group.localizedDisplayName,
                systemImage: section.group.systemImage
              )
            }
            .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
          }
        } header: {
          librarySectionHeader(
            "\(String(localized: "快捷提示")) · \(section.group.localizedDisplayName)",
            count: section.prompts.count
          )
        }
      }

      ForEach(actionSections, id: \.templateLibraryActionSectionID) { section in
        Section {
          ForEach(section.actions) { action in
            actionRow(action, group: section.group)
          }
        } header: {
          librarySectionHeader(
            "\(String(localized: "专业动作")) · \(section.group.localizedDisplayName)",
            count: section.actions.count
          )
        }
      }
    }
    .listStyle(.inset)
    .accessibilityIdentifier("ai-template-library-results")
  }

  private func workflowRow(_ guide: AIPublishingWorkflowGuide) -> some View {
    DisclosureGroup {
      ForEach(guide.prompts) { prompt in
        Button {
          onUsePrompt(prompt)
          dismiss()
        } label: {
          libraryRow(
            title: prompt.localizedDisplayName,
            detail: prompt.group.localizedDisplayName,
            systemImage: prompt.group.systemImage
          )
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
      }
    } label: {
      libraryRow(
        title: guide.localizedTitle,
        detail: guide.prompts.map(\.localizedDisplayName).joined(separator: " · "),
        systemImage: guide.systemImage
      )
    }
  }

  private func actionRow(
    _ action: AIPublishingActionKind,
    group: AIPublishingQuickPromptGroup
  ) -> some View {
    let availability = availabilityForAction(action)
    return Button {
      onPerformAction(action)
      dismiss()
    } label: {
      libraryRow(
        title: action.localizedDisplayName,
        detail: availability.unavailableReason ?? group.localizedDisplayName,
        systemImage: action.promptLibrarySystemImage
      )
    }
    .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
    .disabled(!availability.isEnabled)
    .help(availability.unavailableReason ?? action.localizedDisplayName)
  }

  private func libraryRow(
    title: String,
    detail: String,
    systemImage: String
  ) -> some View {
    HStack(spacing: 12) {
      Image(systemName: systemImage)
        .font(.system(size: WorkbenchIconSize.inline, weight: .medium))
        .foregroundStyle(workbenchAccentColor)
        .frame(width: 28, height: 28)
        .background(
          workbenchAccentColor.opacity(WorkbenchOpacity.selectionBackground),
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.workbenchBody.weight(.medium))
          .foregroundStyle(.primary)
        Text(detail)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(2)
      }

      Spacer(minLength: 12)
    }
    .contentShape(Rectangle())
    .padding(.vertical, WorkbenchSpacing.tight)
  }

  private func librarySectionHeader(_ title: String, count: Int) -> some View {
    HStack {
      Text(title)
      Spacer()
      Text(count, format: .number)
        .monospacedDigit()
    }
  }
}

extension AIPublishingQuickPromptSection {
  fileprivate var templateLibraryPromptSectionID: String { "prompt:\(id)" }
}

extension AIPublishingEditorActionSection {
  fileprivate var templateLibraryActionSectionID: String { "action:\(id)" }
}

extension AIPublishingWorkflowGuide {
  fileprivate var localizedTitle: String {
    switch id {
    case "idea-to-draft": String(localized: "从想法到初稿")
    case "draft-to-finished-article": String(localized: "初稿补完成稿")
    case "complete-article-workbench": String(localized: "完整成稿工作台")
    case "technical-explainer-kit": String(localized: "技术文章增强")
    case "draft-evidence-kit": String(localized: "正文补料工具")
    case "structure-upgrade": String(localized: "结构升级")
    case "evidence-backed-draft": String(localized: "证据驱动写作")
    case "selection-rewrite": String(localized: "选区润色改写")
    case "selection-to-structure": String(localized: "选区整理成结构")
    case "front-matter-pack": String(localized: "标题与 Front Matter")
    case "front-matter-details": String(localized: "路径与摘要细化")
    case "bilingual-publish-metadata": String(localized: "双语发布元数据")
    case "bilingual-release-kit": String(localized: "双语发布套件")
    case "publish-readiness": String(localized: "发布前 AI 审稿")
    case "evidence-and-reader-review": String(localized: "事实与读者校对")
    case "seo-link-image-audit": String(localized: "SEO、链接与图片体检")
    case "link-image-publish-pack": String(localized: "链接图片发布包")
    case "image-publishing-assistant": String(localized: "图片发布助手")
    case "publish-recovery-assistant": String(localized: "发布失败恢复助手")
    case "distribution-pack": String(localized: "发布素材生成")
    case "multi-channel-distribution": String(localized: "多渠道分发")
    case "site-maintenance-assistant": String(localized: "站点内容维护助手")
    case "refresh-and-series-plan": String(localized: "旧文与系列维护")
    default: title
    }
  }
}
