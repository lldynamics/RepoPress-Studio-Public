import PublishingWorkbenchCore
import SwiftUI

struct DefaultRuleExpansionState: Equatable {
  var pathRules = false

  mutating func revealPathRules(
    for navigationDestination: SettingsDestination?,
    legacyHealthDestination: SettingsConfigurationHealthDestination?
  ) {
    guard
      Self.shouldRevealPathRules(
        for: navigationDestination,
        legacyHealthDestination: legacyHealthDestination
      )
    else { return }
    pathRules = true
  }

  static func shouldRevealPathRules(
    for navigationDestination: SettingsDestination?,
    legacyHealthDestination: SettingsConfigurationHealthDestination?
  ) -> Bool {
    navigationDestination == .rules(.paths) || legacyHealthDestination == .defaultRules
  }
}

struct DefaultRuleSettingsView: View {
  let store: WorkbenchStore
  let activeProfileBinding: Binding<SiteProfile>
  let siteKindBinding: Binding<SiteKind>
  let healthDestination: SettingsConfigurationHealthDestination?
  let healthNavigationRequestID: UUID
  let navigationDestination: SettingsDestination?
  let navigationRequestID: UUID
  var openGlobalArticleDefaults: (() -> Void)? = nil
  var body: some View {
    Form {
      DefaultRuleBasicsFocusedSection(
        activeProfileBinding: activeProfileBinding,
        siteKindBinding: siteKindBinding,
        subsectionAnchor: .rulesBasics
      )
      RepositoryDraftDiscoverySettingsSection(
        store: store,
        activeProfileBinding: activeProfileBinding,
        subsectionAnchor: .rulesDiscovery
      )
      DefaultRuleFrontMatterFocusedSection(
        activeProfileBinding: activeProfileBinding,
        subsectionAnchor: .rulesFrontMatter,
        openGlobalArticleDefaults: openGlobalArticleDefaults
      )
      Section {
        DefaultRulePathSection(
          activeProfileBinding: activeProfileBinding,
          shouldFocusPaths: shouldFocusPathRules,
          navigationRequestID: pathNavigationRequestID
        )

        Text("仅在站点目录结构不同时调整；默认值适用于当前站点类型。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      } header: {
        Text("文件路径与模板")
          .settingsSubsectionAnchor(.rulesPaths)
      }
      .accessibilityIdentifier("default-rule-path-rules")
    }
    .formStyle(.grouped)
    .padding(WorkbenchSpacing.content)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("default-rule-settings")
  }

  private var shouldFocusPathRules: Bool {
    DefaultRuleExpansionState.shouldRevealPathRules(
      for: navigationDestination,
      legacyHealthDestination: healthDestination
    )
  }

  private var pathNavigationRequestID: UUID {
    healthDestination == .defaultRules ? healthNavigationRequestID : navigationRequestID
  }

}

private struct DefaultRuleBasicsFocusedSection: View {
  let activeProfileBinding: Binding<SiteProfile>
  let siteKindBinding: Binding<SiteKind>
  var subsectionAnchor: SettingsSubsection? = nil
  @State private var presetReview = SiteRulePresetReviewState()

  var body: some View {
    Section {
      LabeledContent("站点类型") {
        WorkbenchScaledMenuPicker(
          title: String(localized: "站点类型"),
          selection: Binding(
            get: { siteKindBinding.wrappedValue.rawValue },
            set: { value in
              if let kind = SiteKind(rawValue: value) { siteKindBinding.wrappedValue = kind }
            }
          ),
          options: SiteKind.allCases.map {
            .init(value: $0.rawValue, title: $0.localizedDisplayName)
          },
          accessibilityIdentifier: "settings-site-kind-picker"
        )
      }

      HStack(spacing: WorkbenchSpacing.control) {
        Text("快捷套用框架规范：")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)

        ForEach(
          SiteRulePreset.allCases.filter { $0 != .starlight || activeProfile.siteKind == .astro }
        ) { preset in
          Button {
            presetReview.begin(preset, profile: activeProfile)
          } label: {
            HStack(spacing: WorkbenchSpacing.tight) {
              Image(systemName: "wand.and.stars")
                .font(.workbenchMetadata)
              Text(preset.title)
                .font(.workbenchMetadata.weight(.medium))
            }
            .padding(.horizontal, WorkbenchSpacing.control)
            .padding(.vertical, WorkbenchSpacing.tight)
            .background(
              Color(nsColor: .controlBackgroundColor),
              in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
            )
            .overlay(
              RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
            )
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
          .accessibilityIdentifier("site-rule-preset-\(preset.rawValue)")
        }
      }
      .accessibilityElement(children: .contain)

      if presetReview.recovery != nil {
        HStack(spacing: WorkbenchSpacing.control) {
          Text("已应用框架规范；继续编辑前可以撤销。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          Button("撤销套用") {
            if let restored = presetReview.undo(current: activeProfile) {
              activeProfileBinding.wrappedValue = restored
            }
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("site-rule-preset-undo")
        }
      }

      TextField("默认作者", text: activeProfileBinding.defaultAuthor)
        .accessibilityLabel("默认作者")
        .accessibilityValue(
          activeProfile.defaultAuthor.isEmpty ? "未填写" : activeProfile.defaultAuthor)

      TextField("默认标签", text: stringListBinding(\.defaultTags))
        .accessibilityLabel("默认标签")
        .accessibilityValue(
          activeProfile.defaultTags.isEmpty
            ? "未填写" : activeProfile.defaultTags.joined(separator: "，"))

      TextField("默认分类", text: stringListBinding(\.defaultCategories))
        .accessibilityLabel("默认分类")
        .accessibilityValue(
          activeProfile.defaultCategories.isEmpty
            ? "未填写" : activeProfile.defaultCategories.joined(separator: "，"))
    } header: {
      Text("常用默认")
        .settingsSubsectionAnchor(subsectionAnchor)
    }
    .onChange(of: activeProfile) { _, profile in
      presetReview.observe(profile)
    }
    .sheet(
      item: Binding(
        get: { presetReview.pending },
        set: { if $0 == nil { presetReview.cancel() } }
      )
    ) { confirmation in
      SiteRulePresetConfirmationView(
        confirmation: confirmation,
        canApply: presetReview.canApply(to: activeProfile),
        cancelAction: { presetReview.cancel() },
        confirmAction: {
          if let proposed = presetReview.confirm(current: activeProfile) {
            activeProfileBinding.wrappedValue = proposed
          }
        }
      )
    }
  }

  private var activeProfile: SiteProfile {
    activeProfileBinding.wrappedValue
  }

  private func stringListBinding(_ keyPath: WritableKeyPath<SiteProfile, [String]>) -> Binding<
    String
  > {
    Binding(
      get: { activeProfileBinding.wrappedValue[keyPath: keyPath].joined(separator: ", ") },
      set: { value in
        var profile = activeProfileBinding.wrappedValue
        profile[keyPath: keyPath] =
          value
          .split { $0 == "," || $0 == "，" }
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .filter { !$0.isEmpty }
        activeProfileBinding.wrappedValue = profile
      }
    )
  }
}

private struct DefaultRuleFrontMatterFocusedSection: View {
  let activeProfileBinding: Binding<SiteProfile>
  var subsectionAnchor: SettingsSubsection? = nil
  var openGlobalArticleDefaults: (() -> Void)? = nil

  var body: some View {
    Section {
      Picker("文章头信息格式", selection: activeProfileBinding.frontMatterStyle) {
        ForEach(FrontMatterStyle.allCases) { style in
          Text(style.localizedDisplayName).tag(style)
        }
      }
      .accessibilityLabel("文章头信息格式")
      .accessibilityValue(activeProfile.frontMatterStyle.localizedDisplayName)

      TextField("日期格式", text: activeProfileBinding.dateFormat)
        .accessibilityLabel("日期格式")
        .accessibilityValue(activeProfile.dateFormat.isEmpty ? "未填写" : activeProfile.dateFormat)

      Picker("Slug 规则", selection: activeProfileBinding.slugValidationRule) {
        ForEach(SiteSlugValidationRule.allCases) { rule in
          Text(rule.localizedDisplayName).tag(rule)
        }
      }
      .accessibilityLabel("Slug 规则")
      .accessibilityValue(activeProfile.slugValidationRule.localizedDisplayName)

      Toggle("包含 draft 字段", isOn: activeProfileBinding.includeDraftFlagInFrontMatter)
        .accessibilityLabel("文章头信息包含 draft 字段")
        .accessibilityValue(activeProfile.includeDraftFlagInFrontMatter ? "开启" : "关闭")

      Toggle("包含封面图字段", isOn: activeProfileBinding.includeCoverInFrontMatter)
        .accessibilityLabel("文章头信息包含封面图字段")
        .accessibilityValue(activeProfile.includeCoverInFrontMatter ? "开启" : "关闭")

      Toggle(
        "提示正文 H1 与标题重复",
        isOn: Binding(
          get: { activeProfile.resolvedWarnsWhenBodyH1DuplicatesTitle },
          set: { activeProfileBinding.wrappedValue.warnsWhenBodyH1DuplicatesTitle = $0 }
        )
      )
      .help("启用后，正文 H1 与 Front Matter title 相同会在 SEO 检查中显示一条非阻断建议。")
      .accessibilityIdentifier("site-h1-duplicate-warning")

      if let openGlobalArticleDefaults {
        HStack(alignment: .firstTextBaseline, spacing: WorkbenchSpacing.control) {
          Text("所有站点共用的自定义键值对预设可在“编辑器偏好”中设置。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
          Button("前往全局新文章预设", action: openGlobalArticleDefaults)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("settings-jump-to-global-front-matter")
        }
      }
    } header: {
      Text("文章头信息")
        .settingsSubsectionAnchor(subsectionAnchor)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("default-rule-advanced-front-matter")

    Section("Front Matter 预览") {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        Text(generatedFrontMatterPreview)
          .font(.workbenchMetadata.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(WorkbenchSpacing.card)
          .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))

        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text("模拟发布 URL")
            .font(.workbenchMetadata.weight(.medium))
            .foregroundStyle(.workbenchSecondary)

          Text("URL: \(simulatedURLPath)")
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.primary)
        }
      }
      .accessibilityIdentifier("default-rule-front-matter-preview")
    }
  }

  private var activeProfile: SiteProfile {
    activeProfileBinding.wrappedValue
  }

  private var frontMatterPreview: DefaultRuleFrontMatterPreview {
    DefaultRuleFrontMatterPreview.make(profile: activeProfile)
  }

  private var generatedFrontMatterPreview: String {
    frontMatterPreview.frontMatter
  }

  private var simulatedURLPath: String {
    frontMatterPreview.url
  }
}
