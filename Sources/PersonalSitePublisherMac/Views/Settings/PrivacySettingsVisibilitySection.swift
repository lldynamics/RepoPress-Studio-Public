import SwiftUI

struct PrivacySettingsVisibilitySection: View {
  let masksPrivateContent: Binding<Bool>
  let subsectionAnchor: SettingsSubsection?

  init(
    masksPrivateContent: Binding<Bool>,
    subsectionAnchor: SettingsSubsection? = nil
  ) {
    self.masksPrivateContent = masksPrivateContent
    self.subsectionAnchor = subsectionAnchor
  }

  var body: some View {
    Section {
      Toggle(
        String(localized: "遮挡私密预览与路径"),
        isOn: masksPrivateContent
      )
      .accessibilityLabel("遮挡私密文章内容和路径，标题仍显示")
      .accessibilityValue(
        masksPrivateContent.wrappedValue
          ? String(localized: "开启") : String(localized: "关闭")
      )
      .settingsControlAnchor(.privacyMasking)
    } header: {
      Text("私密内容")
        .settingsSubsectionAnchor(subsectionAnchor)
    } footer: {
      Text("列表、搜索与概览会遮挡私密内容和路径；标题仍显示，此设置不加密本地文件。")
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}
