import SwiftUI

/// Shared prompts only fill the conversation's local composer. Sending and
/// any associated data-sharing checks stay on the normal chat path.
struct AIChatWritingPresets: View {
  struct Item: Equatable {
    let name: String
    let instruction: String
    let example: String
  }

  let items: [Item]
  let save: ([Item]) -> Bool
  let insert: (String, String) -> Void
  @State private var selected: Item?
  @State private var name = ""
  @State private var instruction = ""
  @State private var example = ""
  @State private var failed = false

  private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var replacing: Bool { selected?.name == title }
  private var canInsert: Bool {
    !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private var warning: String? {
    if title.utf16.count > 40 || instruction.utf16.count > 4_000 || example.utf16.count > 2_800 {
      return String(localized: "名称最多 40 字，写作要求最多 4,000 字，范例最多 2,800 字。")
    }
    let existing = items.first { $0.name == title }
    if replacing && selected != existing {
      return String(localized: "此预设已更改，请重新选择或另存为新名称。")
    }
    if !replacing && existing != nil {
      return String(localized: "已有同名预设，请从列表中选择后再编辑。")
    }
    if !replacing && items.count >= 16 {
      return String(localized: "最多保存 16 项，请先移除一项。")
    }
    return nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Text("写作预设与范例").font(.workbenchHeadline)
        Spacer()
        Button("新建预设") { select(nil) }
          .buttonStyle(.borderless)
      }
      Text("名称、写作要求和范例会同步到本站其他设备。填入对话后仍需手动发送。")
        .font(.workbenchSupporting)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)
      if !items.isEmpty {
        ScrollView {
          VStack(spacing: WorkbenchSpacing.tight) {
            ForEach(items, id: \.name) { item in
              HStack {
                Button {
                  select(item)
                } label: {
                  HStack {
                    Text(verbatim: item.name).lineLimit(1)
                    Spacer()
                    if selected?.name == item.name { Image(systemName: "checkmark") }
                  }
                  .contentShape(Rectangle())
                }
                .buttonStyle(WorkbenchFocusRingButtonStyle())
                Button {
                  failed = !save(items.filter { $0.name != item.name })
                  if !failed && selected?.name == item.name { select(nil) }
                } label: {
                  Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("移除预设 \(item.name)")
              }
            }
          }
        }
        .frame(height: min(140, CGFloat(items.count) * 26))
        Divider()
      }
      TextField("预设名称", text: $name)
        .accessibilityLabel("预设名称")
      TextField("写作要求", text: $instruction, axis: .vertical)
        .accessibilityLabel("写作要求")
        .lineLimit(3...6)
      TextField("参考范例", text: $example, axis: .vertical)
        .accessibilityLabel("参考范例")
        .lineLimit(3...6)
      if let message = warning ?? (failed ? String(localized: "未能保存写作偏好，请检查工作区状态。") : nil) {
        Text(message).font(.workbenchSupporting).foregroundStyle(WorkbenchTheme.warning)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Button(replacing ? String(localized: "更新预设") : String(localized: "保存预设")) {
          let item = Item(name: title, instruction: instruction, example: example)
          failed = !save([item] + items.filter { $0.name != title })
          if !failed { select(item) }
        }
        .disabled(!canInsert || title.isEmpty || warning != nil)
        .accessibilityIdentifier("ai-writing-preset-save")
        Spacer()
        Button("填入对话") { insert(instruction, example) }
          .workbenchProminentActionStyle()
          .disabled(!canInsert)
          .accessibilityIdentifier("ai-writing-preset-insert")
      }
    }
    .textFieldStyle(.roundedBorder)
    .padding(WorkbenchSpacing.card)
    .frame(width: 340)
  }

  private func select(_ item: Item?) {
    selected = item
    name = item?.name ?? ""
    instruction = item?.instruction ?? ""
    example = item?.example ?? ""
    failed = false
  }
}
