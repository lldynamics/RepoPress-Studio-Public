import SwiftUI

struct MacLiveEditingSetupView: View {
  @ObservedObject var controller: MacLiveEditingController
  @Environment(\.dismiss) private var dismiss
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      HStack(alignment: .center, spacing: WorkbenchSpacing.card) {
        Image(systemName: "person.2.fill")
          .font(.system(size: WorkbenchIconSize.prominent, weight: .semibold))
          .foregroundStyle(workbenchAccentColor)
          .frame(width: 36, height: 36)
          .background(
            workbenchAccentColor.opacity(WorkbenchOpacity.accentBackground),
            in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control, style: .continuous)
          )
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: 2) {
          Text("AI 自动共同编辑")
            .font(.workbenchTitle2)
          Text(controller.providerSummary)
            .font(.workbenchSupporting)
            .foregroundStyle(.workbenchSecondary)
            .textSelection(.enabled)
        }
      }

      VStack(alignment: .leading, spacing: WorkbenchSpacing.card) {
        Text("开启后会向当前服务发送最新未保存的正文，并自动应用小范围修改；不发送资料库、附件或其他文章。")
          .font(.workbenchBody)

        Text("使用当前连接已有的发送授权，不会自动开启远程 AI。私密文章仅允许本地连接。")
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)

        Divider()

        Stepper(value: $controller.requestLimit, in: 1...10) {
          Text(
            String(
              format: String(localized: "本轮最多 %lld 次请求"), Int64(controller.requestLimit))
          )
          .font(.workbenchBody.weight(.medium))
        }
        .accessibilityLabel("共同编辑请求次数上限")

        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          Text("每次正文最多 16,384 个 UTF-16 单位，输出最多 1,024 tokens，可能消耗 API 额度。不自动重试；暂停会取消等待并拒绝迟到结果。")
          Text("重新开启会重置次数；这里不提供每日或金额上限，已发送的请求仍可能计费。")
        }
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      }
      .padding(WorkbenchSpacing.content)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        WorkbenchBackgroundStyle.card,
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card, style: .continuous)
          .strokeBorder(Color.primary.opacity(WorkbenchOpacity.noticeBackground), lineWidth: 1)
      }

      if !controller.readiness() {
        Label("请先在 AI 设置中准备模型、凭据与发送授权。", systemImage: "exclamationmark.triangle.fill")
          .font(.workbenchSupporting)
          .foregroundStyle(WorkbenchTheme.warning)
      }

      HStack {
        Button("取消") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Spacer()
        Button("开启共同编辑") { controller.start() }
          .workbenchProminentActionStyle()
          .disabled(!controller.readiness())
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(WorkbenchSpacing.page)
    .frame(width: 480)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
  }
}
