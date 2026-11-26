import SwiftUI

extension RepositoryWorkspaceView {
  var repositoryGettingStartedGuide: some View {
    WorkbenchSectionGroup("第一次使用，只需三步", systemImage: "list.number") {
      repositoryOnboardingStep(
        number: 1,
        title: "选择站点文件夹",
        detail: "选择保存网站文章和图片的文件夹。"
      )
      Divider()
      repositoryOnboardingStep(
        number: 2,
        title: "检查文件变化",
        detail: "软件会读取同步状态，不会自动修改文件。"
      )
      Divider()
      repositoryOnboardingStep(
        number: 3,
        title: "保存或发布",
        detail: "选择文章后，可以只保存到本地，也可以直接发布上线。"
      )
    }
  }

  func repositoryOnboardingStep(
    number: Int,
    title: LocalizedStringKey,
    detail: LocalizedStringKey
  ) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Text("\(number)")
        .font(.workbenchMetadata.weight(.bold))
        .foregroundStyle(.primary)
        .frame(width: 24, height: 24)
        .background(WorkbenchBackgroundStyle.control, in: Circle())
        .accessibilityLabel("第 \(number) 步")
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.workbenchBody.weight(.semibold))
        Text(detail)
          .font(.workbenchBody)
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .accessibilityElement(children: .combine)
  }
}
