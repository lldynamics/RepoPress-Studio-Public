import SwiftUI

struct EditorArticleDefaultsSection: View {
  var openSiteFrontMatter: (() -> Void)? = nil

  var body: some View {
    Section {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        HStack(alignment: .firstTextBaseline, spacing: WorkbenchSpacing.control) {
          Text("此预设适用于所有站点的新文章；站点专属的作者、标签、分类和路径仍在“内容与路径”中设置。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
          if let openSiteFrontMatter {
            Button("前往站点头信息设置", action: openSiteFrontMatter)
              .buttonStyle(.bordered)
              .controlSize(.small)
              .accessibilityIdentifier("settings-jump-to-site-front-matter")
          }
        }
        DefaultRuleCustomFrontMatterSection()
          .padding(.top, WorkbenchSpacing.tight)
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("settings-global-front-matter-preset")
    } header: {
      Text("新建文章默认")
        .settingsSubsectionAnchor(.appearanceDefaults)
    }
  }
}
