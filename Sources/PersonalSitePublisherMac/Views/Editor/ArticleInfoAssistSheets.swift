import SwiftUI

enum ArticleInfoFieldSelectionHelper {
  static func missingFieldIDs(in fields: [ArticleInfoFieldOption]) -> Set<String> {
    Set(
      fields.compactMap { option in
        let text = option.value.joined(separator: ", ").trimmingCharacters(
          in: .whitespacesAndNewlines)
        return text.isEmpty ? option.id : nil
      }
    )
  }
}

struct ArticleInfoFieldPickerSheet: View {
  private static let onDeviceSupportedIDs: Set<String> = ["title", "summary", "tags"]

  @Environment(\.dismiss) private var dismiss
  let picker: ArticleInfoPicker
  let onGenerate: (Set<String>) -> Void
  let onGenerateOnDevice: ((Set<String>) -> Void)?
  @State private var selected: Set<String>

  init(
    picker: ArticleInfoPicker,
    onGenerate: @escaping (Set<String>) -> Void,
    onGenerateOnDevice: ((Set<String>) -> Void)? = nil
  ) {
    self.picker = picker
    self.onGenerate = onGenerate
    self.onGenerateOnDevice = onGenerateOnDevice
    _selected = State(initialValue: Set(picker.fields.filter(\.isSelected).map(\.id)))
  }

  var body: some View {
    let missingIDs = ArticleInfoFieldSelectionHelper.missingFieldIDs(in: picker.fields)
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.control) {
        Label("补全文章信息", systemImage: "list.bullet.rectangle")
          .font(.workbenchHeadline)
        Spacer()
        Button("仅选空缺") {
          selected = missingIDs
        }
        .buttonStyle(.borderless)
        .disabled(missingIDs.isEmpty)
        .accessibilityIdentifier("article-info-select-missing")

        Button("全选") {
          selected = Set(picker.fields.map(\.id))
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("article-info-select-all")

        Button("清空") {
          selected.removeAll()
        }
        .buttonStyle(.borderless)
        .disabled(selected.isEmpty)
        .accessibilityIdentifier("article-info-clear-selection")
      }
      Text("选择要生成建议的字段。生成后可以逐项确认。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)

      ForEach(picker.fields) { field in
        Toggle(isOn: binding(for: field.id)) {
          VStack(alignment: .leading, spacing: 2) {
            Text(field.title)
              .font(.workbenchBody.weight(.medium))
            ArticleInfoValueText(values: field.value)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(2)
          }
        }
        .toggleStyle(.checkbox)
        .accessibilityIdentifier("article-info-field-\(field.id)")
      }

      Text("将发送站点名称、写作风格、文章标题、Slug、摘要、标签、分类和正文摘录。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .fixedSize(horizontal: false, vertical: true)

      HStack {
        Button("取消", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Spacer()
        if let onGenerateOnDevice {
          let onDeviceSelection = selected.intersection(Self.onDeviceSupportedIDs)
          Button {
            onGenerateOnDevice(onDeviceSelection)
          } label: {
            Label("Apple 本机生成", systemImage: "apple.intelligence")
          }
          .disabled(onDeviceSelection.isEmpty)
          .help("使用 Apple 本机基础模型离线生成标题、摘要或标签（支持私密文章，零 API 费用）")
          .accessibilityIdentifier("article-info-generate-apple-foundation")
        }
        Button("生成建议") { onGenerate(selected) }
          .workbenchProminentActionStyle()
          .keyboardShortcut(.defaultAction)
          .disabled(selected.isEmpty)
          .accessibilityIdentifier("article-info-generate")
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(minWidth: 460, idealWidth: 520)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("article-info-field-picker")
  }

  private func binding(for id: String) -> Binding<Bool> {
    Binding(
      get: { selected.contains(id) },
      set: { isOn in
        if isOn { selected.insert(id) } else { selected.remove(id) }
      }
    )
  }
}

struct ArticleInfoRequestStatusSheet<Icon: View>: View {
  @Environment(\.dismiss) private var dismiss
  let message: String
  @ViewBuilder let icon: () -> Icon

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.content) {
      Label("补全文章信息", systemImage: "list.bullet.rectangle")
        .font(.workbenchHeadline)
      HStack(spacing: WorkbenchSpacing.control) {
        icon()
        Text(message)
          .font(.workbenchBody)
      }
      .accessibilityElement(children: .combine)
      HStack {
        Spacer()
        Button("关闭", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(minWidth: 460)
    .onExitCommand { dismiss() }
  }
}

struct ArticleInfoResultSheet: View {
  private enum Tab: Hashable {
    case fields
    case rawResponse
  }

  @Environment(\.dismiss) private var dismiss
  let details: ArticleInfoResultDetails
  let notice: String?
  let projectFileMessage: ArticleInfoFeedback?
  let onApply: (([ArticleInfoReviewField]) -> ArticleInfoFeedback)?
  let onUndo: ((UUID) -> ArticleInfoFeedback)?

  @State private var fields: [ArticleInfoReviewField]
  @State private var tab: Tab = .fields
  @State private var feedback: ArticleInfoFeedback?
  @State private var didApply = false

  init(
    details: ArticleInfoResultDetails,
    notice: String? = nil,
    fields: [ArticleInfoReviewField] = [],
    projectFileMessage: ArticleInfoFeedback? = nil,
    onApply: (([ArticleInfoReviewField]) -> ArticleInfoFeedback)? = nil,
    onUndo: ((UUID) -> ArticleInfoFeedback)? = nil
  ) {
    self.details = details
    self.notice = notice
    self.projectFileMessage = projectFileMessage
    self.onApply = onApply
    self.onUndo = onUndo
    _fields = State(initialValue: fields)
  }

  private var hasReview: Bool { !details.isTruncated && !fields.isEmpty && onApply != nil }

  var body: some View {
    VStack(spacing: 0) {
      header
      if details.isTruncated {
        status(details.truncationMessage, severity: .warning)
      } else if let notice {
        status(notice, severity: .info)
      }

      Divider()

      if hasReview {
        Picker("预览视图", selection: $tab) {
          Text("逐项勾选").tag(Tab.fields)
          Text("完整响应").tag(Tab.rawResponse)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 240)
        .padding(.vertical, WorkbenchSpacing.control)
        Divider()
      }

      if hasReview && tab == .fields {
        fieldsContent
      } else {
        rawResponse
      }

      if let feedback {
        status(feedback.message, severity: feedback.severity)
      }
      if let projectFileMessage {
        status(projectFileMessage.message, severity: projectFileMessage.severity)
      }

      Divider()
      footer
    }
    .frame(minWidth: 640, idealWidth: 760, minHeight: 480, idealHeight: 620)
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(details.title)
    .accessibilityIdentifier("article-info-result")
  }

  private var header: some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Label(details.title, systemImage: "sparkles.rectangle.stack")
          .font(.workbenchHeadline)
        Text(details.draftTitle)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }

      Spacer()

      if !details.modelLabel.isEmpty {
        Text(details.modelLabel)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .padding(WorkbenchSpacing.content)
  }

  private var fieldsContent: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
        if fields.count > 1 && !didApply {
          HStack(spacing: WorkbenchSpacing.control) {
            let selectedCountText = fields.filter(\.isSelected).count.formatted()
            let totalCountText = fields.count.formatted()
            Text("已选 \(selectedCountText) / \(totalCountText) 个字段")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
            Spacer()
            Button("全选") {
              for index in fields.indices {
                fields[index].isSelected = true
              }
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("article-info-review-select-all")

            Button("清空") {
              for index in fields.indices {
                fields[index].isSelected = false
              }
            }
            .buttonStyle(.borderless)
            .disabled(fields.allSatisfy { !$0.isSelected })
            .accessibilityIdentifier("article-info-review-clear-selection")
          }
        }

        ForEach($fields) { $item in
          ArticleInfoReviewFieldRow(item: $item)
        }
      }
      .disabled(didApply)
      .padding(WorkbenchSpacing.content)
    }
  }

  private var rawResponse: some View {
    ScrollView {
      Text(details.response)
        .font(.workbenchBody.monospaced())
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(WorkbenchSpacing.content)
    }
  }

  private var footer: some View {
    HStack {
      Button("关闭", role: .cancel) { dismiss() }
        .keyboardShortcut(.cancelAction)

      Spacer()

      if let recordID = feedback?.undoRecordID, let onUndo {
        Button("撤销") { feedback = onUndo(recordID) }
          .accessibilityIdentifier("article-info-undo")
      } else if hasReview && !didApply && tab == .fields, let onApply {
        let selectedCount = fields.filter(\.isSelected).count
        Button {
          let result = onApply(fields)
          feedback = result
          didApply = result.undoRecordID != nil
        } label: {
          Label("应用所选 \(selectedCount) 个字段", systemImage: "checkmark.circle")
        }
        .workbenchProminentActionStyle()
        .keyboardShortcut(.defaultAction)
        .disabled(selectedCount == 0)
        .accessibilityIdentifier("article-info-apply-selected")
      } else if !hasReview || tab == .rawResponse {
        Button("复制完整内容") {
          ClipboardWriter.copy(
            details.response,
            successMessage: String(localized: "已复制完整内容。")
          ) { message, status in
            feedback = .init(
              message: message, severity: status == .success ? .success : .warning,
              undoRecordID: nil)
          }
        }
        .accessibilityIdentifier("article-info-copy-response")
      }
    }
    .padding(WorkbenchSpacing.content)
  }

  private func status(_ message: String, severity: AccessibleStatusSeverity) -> some View {
    AccessibleStatusMessage(message: message, severity: severity)
      .padding(.horizontal, WorkbenchSpacing.content)
      .padding(.bottom, WorkbenchSpacing.control)
  }
}

private struct ArticleInfoReviewFieldRow: View {
  @Binding var item: ArticleInfoReviewField
  @State private var didCopyValue = false

  var body: some View {
    let joinedSelected = item.selectedValue.joined(separator: ", ").trimmingCharacters(
      in: .whitespacesAndNewlines)
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.control) {
        Toggle(item.title, isOn: $item.isSelected)
          .font(.workbenchBody.weight(.semibold))
          .toggleStyle(.checkbox)
          .accessibilityIdentifier("article-info-review-field-\(item.id)")

        if item.selectedValue == item.originalValue && !joinedSelected.isEmpty {
          Text("与原值相同")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }

        Spacer()

        if !joinedSelected.isEmpty {
          Button {
            ClipboardWriter.copy(
              joinedSelected,
              successMessage: String(localized: "已复制建议值。")
            ) { _ in
              didCopyValue = true
            }
          } label: {
            Label(
              didCopyValue ? "已复制" : "复制建议值",
              systemImage: didCopyValue ? "checkmark" : "doc.on.doc"
            )
            .font(.workbenchMetadata)
          }
          .buttonStyle(.borderless)
          .accessibilityIdentifier("article-info-copy-field-\(item.id)")
        }
      }

      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        valueLabel(String(localized: "生成时原值"))
        ArticleInfoValueText(values: item.originalValue)
          .textSelection(.enabled)

        if item.candidates.count > 1 {
          Picker("建议值", selection: $item.candidateIndex) {
            ForEach(item.candidates.indices, id: \.self) { index in
              Text(item.candidates[index].joined(separator: ", "))
                .tag(index)
            }
          }
          .accessibilityIdentifier("article-info-candidate-\(item.id)")
        } else {
          valueLabel(String(localized: "建议值"))
        }
        ArticleInfoValueText(values: item.selectedValue)
          .textSelection(.enabled)
      }
      .padding(.leading, WorkbenchSpacing.icon)
    }
    .padding(WorkbenchSpacing.control)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
  }

  private func valueLabel(_ title: String) -> some View {
    Text(title)
      .font(.workbenchMetadata.weight(.semibold))
      .foregroundStyle(.workbenchSecondary)
  }
}

private struct ArticleInfoValueText: View {
  let values: [String]

  var body: some View {
    let value = values.joined(separator: ", ")
    if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      Text("未填写").font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
    } else {
      Text(value).font(.workbenchMetadata)
    }
  }
}
