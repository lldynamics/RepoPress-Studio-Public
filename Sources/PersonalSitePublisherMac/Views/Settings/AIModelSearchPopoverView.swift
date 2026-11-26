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
        TextField(String(localized: "搜索模型 (如 r1, sonnet, gemini, flash...)"), text: $searchText)
          .textFieldStyle(.plain)
          .font(.workbenchBody)
          .accessibilityLabel(
            String(localized: "搜索模型 (如 r1, sonnet, gemini, flash...)")
          )
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
        }
      }
      .padding(WorkbenchSpacing.control)
      .background(Color.primary.opacity(0.04))

      Text("候选模型的文本接口能力未验证；请选择后主动测试。")
        .font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        .padding(.horizontal, WorkbenchSpacing.control)
      Divider()

      if filteredModels.isEmpty {
        VStack(spacing: 6) {
          Spacer()
          Image(systemName: "questionmark.folder")
            .font(.workbenchTitle2)
            .foregroundStyle(.workbenchSecondary)
          Text("未找到包含 \"\(searchText)\" 的模型")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          Spacer()
        }
        .frame(minHeight: 140)
      } else {
        ScrollView {
          LazyVStack(spacing: 2) {
            ForEach(filteredModels) { descriptor in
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
                  descriptor.id == selectedModel
                    ? WorkbenchTheme.brand.opacity(0.08)
                    : Color.clear,
                  in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
                )
              }
              .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
            }
          }
          .padding(WorkbenchSpacing.icon)
        }
        .frame(minHeight: 200, maxHeight: 320)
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
    .frame(width: 360)
  }
}
