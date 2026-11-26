import PublishingAICore
import SwiftUI

struct AIConnectionAliasField: View {
  let connection: AIConnectionProfile
  let save: (UUID, String) -> Bool
  @State private var draftName: String
  @State private var hasSaveFailure = false
  @FocusState private var isFocused: Bool

  init(connection: AIConnectionProfile, save: @escaping (UUID, String) -> Bool) {
    self.connection = connection
    self.save = save
    _draftName = State(initialValue: connection.name)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Text("连接别名").font(.workbenchBody.weight(.semibold))
        Spacer()
        if normalizedName == connection.name {
          Label("已保存", systemImage: "checkmark.seal")
            .font(.workbenchMetadata).foregroundStyle(WorkbenchTheme.success)
        }
      }
      TextField("例如：OpenAI 写作、工作账号", text: $draftName)
        .focused($isFocused)
        .onSubmit(commit)
        .accessibilityLabel("AI 连接别名")
        .accessibilityIdentifier("settings-ai-connection-alias")
        .modifier(AISettingsInputSurface(isFocused: isFocused))
      HStack(alignment: .center, spacing: WorkbenchSpacing.control) {
        Button("保存别名", action: commit)
          .workbenchProminentActionStyle()
          .disabled(normalizedName.isEmpty || normalizedName == connection.name)
          .accessibilityIdentifier("settings-ai-save-alias")
        if normalizedName != connection.name {
          Text("待保存修改")
            .font(.workbenchMetadata.weight(.medium)).foregroundStyle(WorkbenchTheme.warning)
        }
      }
      Text("这个名称用于设置和对话中的连接选择，不改变服务地址、API Key 或站点绑定。")
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
      if hasSaveFailure {
        AccessibleStatusMessage(
          message: String(localized: "别名未保存，请填写非空名称后重试。"), severity: .error)
      }
    }
    .onChange(of: isFocused) { wasFocused, focused in
      if wasFocused && !focused { commit() }
    }
    .onChange(of: connection.name) { _, name in
      if !isFocused { draftName = name }
    }
    .onChange(of: draftName) { _, _ in hasSaveFailure = false }
  }

  private var normalizedName: String {
    draftName.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func commit() {
    guard normalizedName != connection.name else { return }
    guard !normalizedName.isEmpty, !connection.config.isRetiredAccountConnection,
      save(connection.id, normalizedName)
    else {
      hasSaveFailure = true
      return
    }
    draftName = normalizedName
    hasSaveFailure = false
  }
}
