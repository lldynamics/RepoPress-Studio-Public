import SwiftUI

struct SiteRulePresetConfirmationView: View {
  let confirmation: SiteRulePresetConfirmation
  let canApply: Bool
  let cancelAction: () -> Void
  let confirmAction: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        Text("预览框架规范变化")
          .font(.workbenchTitle3.weight(.semibold))
          .accessibilityAddTraits(.isHeader)
        LabeledContent("目标站点", value: confirmation.target.profile.name)
        LabeledContent("快捷套用框架规范", value: confirmation.preset.title)
        Text("确认后将一次应用以下规则。现有文章不会被重写；新建和后续发布会使用这些规则。")
          .foregroundStyle(.workbenchSecondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(WorkbenchSpacing.page)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
          if confirmation.changes.isEmpty {
            Label("当前规则已经与此规范一致。", systemImage: "checkmark.circle")
          }
          ForEach(confirmation.changes) { change in
            VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
              Text(change.field.title).font(.workbenchBody.weight(.semibold))
              LabeledContent("当前值") { ruleValue(change.before) }
              LabeledContent("应用后") { ruleValue(change.after) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("site-rule-preset-change-\(change.id.rawValue)")
            Divider()
          }
          if !canApply && !confirmation.changes.isEmpty {
            Label("站点或配置已变化，请取消并重新预览框架规范。", systemImage: "exclamationmark.triangle")
              .foregroundStyle(WorkbenchTheme.warning)
              .accessibilityIdentifier("site-rule-preset-stale-warning")
          }
        }
        .padding(WorkbenchSpacing.page)
      }
      Divider()
      HStack {
        Button("取消", action: cancelAction)
          .keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("site-rule-preset-cancel")
        Spacer()
        Text("将更新 \(confirmation.changes.count) 项发布规则")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Button("应用框架规范", action: confirmAction)
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .disabled(!canApply)
          .accessibilityIdentifier("site-rule-preset-confirm")
      }
      .padding(WorkbenchSpacing.content)
    }
    .frame(minWidth: 640, idealWidth: 720, minHeight: 480, idealHeight: 600)
    .workbenchGlassContainer(material: .regularMaterial)
    .accessibilityIdentifier("site-rule-preset-review")
  }

  private func ruleValue(_ value: String) -> some View {
    Text(value.isEmpty ? String(localized: "未填写") : value)
      .font(.workbenchMetadata.monospaced())
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
  }
}
