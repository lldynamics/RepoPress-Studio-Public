import SwiftUI

struct WorkspaceWritingLayoutMenu: View {
  let selectedLayout: String
  @Binding var preferredLayout: String
  @Binding var toolbarLabels: Bool
  @Binding var floatingAssistant: Bool
  let windowSession: WorkspaceWindowSession
  let applyLayout: (String) -> Void
  @AppStorage(WritingExperience.key) private var experience = ""
  @AppStorage("writing.compactFormatting") private var compactFormatting = false
  @AppStorage("writing.showSummary") private var showSummary = false
  @AppStorage("writing.showCover") private var showCover = false

  var body: some View {
    Menu {
      Menu("写作方式") {
        ForEach(WritingExperience.allCases) { choice in
          Button {
            if experience == choice.id { applyLayout(choice.layout) }
            choice.choose()
          } label: {
            if experience == choice.id {
              Label(choice.title, systemImage: "checkmark")
            } else {
              Text(choice.title)
            }
          }
          .help(choice.detail)
          .accessibilityIdentifier("writing-experience-" + choice.id)
        }
      }
      Divider()
      Button("标准三栏") { applyLayout("standard") }
      Button("写作与列表") { applyLayout("writing") }
      Button("校对与信息") { applyLayout("review") }
      Button("发布与检查") { applyLayout("publish") }
      Divider()
      Menu("启动布局") {
        Button("记住当前布局预设") { preferredLayout = selectedLayout }
        Button("恢复默认启动布局") { preferredLayout = "standard" }
      }
      Menu("显示选项") {
        Toggle("精简格式工具栏", isOn: $compactFormatting)
        Toggle("显示工具文字", isOn: $toolbarLabels)
        Divider()
        Toggle("列表显示摘要", isOn: $showSummary)
        Toggle("列表显示封面", isOn: $showCover)
        Divider()
        Button(
          floatingAssistant ? String(localized: "收起浮动助手") : String(localized: "浮动 AI 助手"),
          action: {
            if !floatingAssistant && windowSession.inspectorTab == .assistant {
              windowSession.inspectorTab = .information
            }
            floatingAssistant.toggle()
          })
      }
    } label: {
      Label("写作布局", systemImage: "rectangle.3.group").labelStyle(.iconOnly)
    }
    .help("写作布局")
    .accessibilityIdentifier("writing-layout-menu")
    .onChange(of: experience) { _, value in
      if let mode = WritingExperience(rawValue: value) { applyLayout(mode.layout) }
    }
  }
}
