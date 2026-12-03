import PublishingAICore
import PublishingCoreSupport
import SwiftUI

/// Discovery metadata is a candidate list, not proof that this endpoint can chat.
/// Only an explicit provider non-chat declaration excludes a model; heuristics
/// never make a candidate look verified. Display order is stable by ID.
enum AIModelSelectionPresentation {
  static func candidates(from models: [AIModelDescriptor]) -> [AIModelDescriptor] {
    var byID: [String: AIModelDescriptor] = [:]
    for model in models where !model.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      if let prior = byID[model.id], prior.hasProviderMetadata { continue }
      byID[model.id] = model
    }
    return byID.values
      .filter { !$0.hasProviderMetadata || $0.isChat }
      .sorted { $0.id < $1.id }
  }
}

struct AIModelSearchPopoverView: View {
  let models: [AIModelDescriptor]
  let selectedModel: String
  let onSelect: (String) -> Void
  @State private var searchText = ""
  @State private var highlightedIndex = 0
  @FocusState private var isSearchFocused: Bool

  var filteredModels: [AIModelDescriptor] {
    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      return AIModelSelectionPresentation.candidates(from: models)
    }
    return AIModelSelectionPresentation.candidates(from: models).filter {
      $0.id.localizedCaseInsensitiveContains(trimmed)
        || $0.name.localizedCaseInsensitiveContains(trimmed)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.workbenchSecondary)
          .accessibilityHidden(true)
        TextField(String(localized: "搜索模型（如 r1、sonnet、gemini、flash…）"), text: $searchText)
          .textFieldStyle(.plain)
          .font(.workbenchBody)
          .focused($isSearchFocused)
          .onSubmit {
            guard filteredModels.indices.contains(highlightedIndex) else { return }
            onSelect(filteredModels[highlightedIndex].id)
          }
          .accessibilityLabel(String(localized: "搜索候选模型"))
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
              .frame(minWidth: 24, minHeight: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
          .help(String(localized: "清空模型搜索词"))
          .accessibilityLabel(String(localized: "清空模型搜索词"))
        }
      }
      .padding(WorkbenchSpacing.control)
      .background(WorkbenchBackgroundStyle.subtle)

      Text("候选模型的文本接口能力未验证；请选择后主动测试。")
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        .padding(.horizontal, WorkbenchSpacing.control)
        .padding(.vertical, WorkbenchSpacing.tight)
      Divider()

      if filteredModels.isEmpty {
        EmptyStateView(
          title: "未找到匹配的候选模型",
          message: "没有包含「\(searchText)」的模型标识或名称。",
          systemImage: "questionmark.folder",
          density: .compactPane
        )
        .frame(minHeight: 150)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 2) {
              ForEach(Array(filteredModels.enumerated()), id: \.element.id) { index, descriptor in
                let isHighlighted = index == highlightedIndex
                Button {
                  onSelect(descriptor.id)
                } label: {
                  HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                      Text(descriptor.name)
                        .font(.workbenchBody.monospaced())
                        .foregroundStyle(Color.primary)
                      if descriptor.id != descriptor.name {
                        Text(descriptor.id)
                          .font(.workbenchMetadata.monospaced())
                          .foregroundStyle(.workbenchSecondary)
                      }
                      AIModelMetadataView(model: descriptor)
                    }

                    Spacer()

                    if descriptor.hasProviderMetadata, descriptor.isReasoning {
                      Text("深度思考")
                        .font(.workbenchMetadata.weight(.medium))
                        .padding(.horizontal, WorkbenchSpacing.tight)
                        .padding(.vertical, 2)
                        .background(WorkbenchBackgroundStyle.subtle, in: Capsule())
                        .foregroundStyle(.workbenchSecondary)
                    }

                    if descriptor.hasProviderMetadata, descriptor.isVision {
                      Text("多模态")
                        .font(.workbenchMetadata.weight(.medium))
                        .padding(.horizontal, WorkbenchSpacing.tight)
                        .padding(.vertical, 2)
                        .background(WorkbenchBackgroundStyle.subtle, in: Capsule())
                        .foregroundStyle(.workbenchSecondary)
                    }

                    if descriptor.id == selectedModel {
                      Image(systemName: "checkmark")
                        .font(.workbenchMetadata.weight(.bold))
                        .foregroundStyle(WorkbenchTheme.brand)
                    }
                  }
                  .padding(.horizontal, WorkbenchSpacing.control)
                  .padding(.vertical, WorkbenchSpacing.icon)
                  .contentShape(Rectangle())
                  .background(
                    isHighlighted
                      ? WorkbenchTheme.brand.opacity(0.14)
                      : (descriptor.id == selectedModel
                        ? WorkbenchTheme.brand.opacity(0.08)
                        : Color.clear),
                    in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
                  )
                }
                .id(descriptor.id)
                .buttonStyle(
                  WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
              }
            }
            .padding(WorkbenchSpacing.icon)
          }
          .frame(minHeight: 200, maxHeight: 320)
          .onChange(of: highlightedIndex) { _, newIndex in
            guard filteredModels.indices.contains(newIndex) else { return }
            proxy.scrollTo(filteredModels[newIndex].id, anchor: .center)
          }
        }
      }

      Divider()

      HStack {
        Text(
          String(
            format: String(localized: "共 %lld 个候选模型"),
            Int64(AIModelSelectionPresentation.candidates(from: models).count))
        )
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        Spacer()
        if !searchText.isEmpty {
          Text("已筛选出 \(filteredModels.count) 个")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
      }
      .padding(.horizontal, WorkbenchSpacing.control)
      .padding(.vertical, WorkbenchSpacing.icon)
    }
    .frame(minWidth: 420, idealWidth: 440)
    .onAppear {
      if let selectedIndex = filteredModels.firstIndex(where: { $0.id == selectedModel }) {
        highlightedIndex = selectedIndex
      }
      isSearchFocused = true
    }
    .onChange(of: searchText) { _, _ in
      highlightedIndex = 0
    }
    .onKeyPress(.downArrow) {
      guard !filteredModels.isEmpty else { return .ignored }
      highlightedIndex = min(highlightedIndex + 1, filteredModels.count - 1)
      return .handled
    }
    .onKeyPress(.upArrow) {
      guard !filteredModels.isEmpty else { return .ignored }
      highlightedIndex = max(highlightedIndex - 1, 0)
      return .handled
    }
  }
}
