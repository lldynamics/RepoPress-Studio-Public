import PublishingWorkbenchCore
import SwiftUI

struct DefaultRuleCustomFrontMatterSection: View {
  @AppStorage(NewArticleFrontMatterPreset.preferenceKey)
  private var customFrontMatterPreset = NewArticleFrontMatterPreset.recommended
  @State private var pendingReplacement: String?
  @State private var showsReplacementConfirmation = false

  var body: some View {
    // The parent owns the Section and DisclosureGroup so Form sections never nest.
    VStack(alignment: .leading, spacing: 8) {
      Text("使用平面 YAML 定义新建文章的附加字段（支持字符串、布尔、数字和 JSON 数组），不修改已有文章或标题、日期、发布状态等受管理字段。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)

      FrontMatterPresetTextEditor(text: $customFrontMatterPreset)
        .frame(minHeight: 90)
        .accessibilityLabel("自定义 Front-matter 预设字段")
        .overlay(
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
            .stroke(Color.primary.opacity(0.15), lineWidth: 1)
        )

      if let issue = NewArticleFrontMatterPreset.validationIssue(customFrontMatterPreset) {
        Label(issue.message, systemImage: "exclamationmark.triangle")
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.warning)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("front-matter-preset-validation")
      }

      HStack {
        Button("常用推荐模板") {
          requestReplacement(NewArticleFrontMatterPreset.recommended)
        }
        .buttonStyle(.borderless)
        .font(.workbenchMetadata)

        Spacer()

        Button("清空预设") {
          requestReplacement("")
        }
        .buttonStyle(.borderless)
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .disabled(customFrontMatterPreset.isEmpty)
      }
    }
    .padding(.vertical, WorkbenchSpacing.tight)
    .reportSettingsPreferenceChanges(customFrontMatterPreset)
    .alert("替换自定义预设？", isPresented: $showsReplacementConfirmation) {
      Button("替换预设", role: .destructive) {
        guard let replacement = pendingReplacement else { return }
        customFrontMatterPreset = replacement
        pendingReplacement = nil
      }
      Button("取消", role: .cancel) { pendingReplacement = nil }
    } message: {
      Text("此操作会替换当前输入。")
    }
  }

  private func requestReplacement(_ replacement: String) {
    guard replacement != customFrontMatterPreset else { return }
    pendingReplacement = replacement
    showsReplacementConfirmation = true
  }
}
