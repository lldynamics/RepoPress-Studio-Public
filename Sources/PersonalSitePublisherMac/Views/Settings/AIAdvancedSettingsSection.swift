import PublishingAICore
import PublishingCoreSupport
import SwiftUI

struct AIAdvancedSettingsSection: View {
  @Binding var settings: AIProviderAdvancedSettings
  let reasoningSupport: AIProviderCapabilitySupport
  var subsectionAnchor: SettingsSubsection? = nil
  /// The settings navigator can provide this binding to expand the disclosure before scrolling.
  var isExpanded: Binding<Bool>? = nil

  @State private var localDisclosureExpanded = false

  var body: some View {
    Section {
      DisclosureGroup(isExpanded: disclosureBinding) {
        networkProxyContent
        conversationGenerationContent
      } label: {
        Label("高级 AI 设置", systemImage: "slider.horizontal.3")
          .accessibilityIdentifier("settings-ai-advanced-disclosure")
      }
    } header: {
      Text("参数与网络")
        .settingsSubsectionAnchor(subsectionAnchor)
    }
  }

  private var disclosureBinding: Binding<Bool> {
    isExpanded ?? $localDisclosureExpanded
  }

  private var networkProxyContent: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Text("网络代理").font(.workbenchHeadline)
      Text("此代理仅对当前连接的 AI 网络请求生效。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      Toggle("配置 AI 独立网络代理", isOn: proxyEnabledBinding)
        .accessibilityIdentifier("settings-ai-proxy-toggle")
      if settings.proxyURL != nil {
        TextField(
          "代理地址（如 http://127.0.0.1:7890 或 socks5://127.0.0.1:7890）",
          text: proxyURLBinding
        )
        .font(.workbenchBody.monospaced())
        .accessibilityLabel(
          String(localized: "代理地址（如 http://127.0.0.1:7890 或 socks5://127.0.0.1:7890）")
        )
        .accessibilityIdentifier("settings-ai-proxy-url-input")
      }
    }
  }

  private var conversationGenerationContent: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Text("模型生成与推理参数").font(.workbenchHeadline)
      Text("以下设置仅对当前连接的聊天生成生效。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      Picker("思考深度", selection: $settings.reasoningPreference) {
        ForEach(AIProviderReasoningPreference.allCases) { preference in
          Text(verbatim: preference.localizedTitle).tag(preference)
        }
      }
      .disabled(reasoningSupport == .unsupported)
      .accessibilityHint(reasoningAccessibilityHint)

      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        LabeledContent("采样温度") {
          HStack(spacing: WorkbenchSpacing.control) {
            Slider(value: temperatureBinding, in: 0...2, step: 0.1)
              .frame(minWidth: 160)
            Text(
              settings.temperature != nil
                ? String(format: "%.1f", settings.normalizedTemperature ?? 0.7)
                : "默认 0.7"
            )
            .font(.workbenchBody.monospacedDigit())
            .frame(minWidth: 64, alignment: .trailing)
            .fixedSize(horizontal: true, vertical: false)

            if settings.temperature != nil {
              Button {
                settings.temperature = nil
              } label: {
                Image(systemName: "arrow.counterclockwise")
                  .font(.workbenchMetadata)
                  .foregroundStyle(.workbenchSecondary)
                  .frame(width: 24, height: 24)
                  .contentShape(Rectangle())
              }
              .buttonStyle(
                WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge)
              )
              .help("恢复默认采样温度（0.7）")
              .accessibilityLabel("恢复默认采样温度")
            }
          }
        }
        HStack {
          Text("0.0 精确严谨").font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
          Spacer()
          Text("0.7 平衡默认").font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
          Spacer()
          Text("2.0 创意发散").font(.workbenchMetadata).foregroundStyle(.workbenchSecondary)
        }
      }

      LabeledContent("最大输出 Tokens") {
        HStack(spacing: WorkbenchSpacing.control) {
          Stepper(
            value: maximumTokensBinding,
            in: 256...AIProviderAdvancedSettings.maximumOutputTokenLimit,
            step: 256
          ) {
            Text(
              settings.maximumOutputTokens != nil
                ? "\(settings.normalizedMaximumOutputTokens ?? 4096)"
                : "自动（4,096）"
            )
            .font(.workbenchBody.monospacedDigit())
          }
          if settings.maximumOutputTokens != nil {
            Button {
              settings.maximumOutputTokens = nil
            } label: {
              Image(systemName: "arrow.counterclockwise")
                .font(.workbenchMetadata)
                .foregroundStyle(.workbenchSecondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(
              WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge)
            )
            .help("恢复自动输出 Token 限制")
            .accessibilityLabel("恢复自动输出 Token 限制")
          }
        }
      }

      systemPromptContent
      if hasConversationParameterOverrides {
        HStack {
          Spacer()
          Button("恢复自动参数") {
            settings = AIProviderAdvancedSettings(
              proxyURL: settings.proxyURL,
              fallbackProfileID: settings.fallbackProfileID
            )
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        }
      }
    }
  }

  private var systemPromptContent: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("聊天自定义系统指令")
        Spacer()
        Text(
          verbatim:
            "\(settings.normalizedSystemPrompt.count)/\(AIProviderAdvancedSettings.maximumSystemPromptLength)"
        )
        .font(.workbenchMetadata.monospacedDigit())
        .foregroundStyle(.workbenchSecondary)
      }
      TextEditor(text: systemPromptBinding)
        .font(.workbenchBody)
        .frame(minHeight: 72, maxHeight: 120)
        .padding(WorkbenchSpacing.tight)
        .background(
          Color.primary.opacity(0.035),
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        )
        .overlay {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
            .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        }
        .accessibilityLabel("聊天自定义系统指令")
    }
  }

  private var hasConversationParameterOverrides: Bool {
    !settings.normalizedSystemPrompt.isEmpty
      || settings.normalizedTemperature != nil
      || settings.normalizedMaximumOutputTokens != nil
      || settings.reasoningPreference != .automatic
  }

  private var systemPromptBinding: Binding<String> {
    Binding(
      get: { settings.systemPrompt },
      set: {
        settings.systemPrompt = String(
          $0.prefix(AIProviderAdvancedSettings.maximumSystemPromptLength))
      })
  }

  private var temperatureBinding: Binding<Double> {
    Binding(
      get: { settings.normalizedTemperature ?? 0.7 },
      set: {
        settings.temperature = min(2, max(0, $0))
      })
  }

  private var maximumTokensBinding: Binding<Int> {
    Binding(
      get: { settings.normalizedMaximumOutputTokens ?? 4_096 },
      set: {
        settings.maximumOutputTokens = min(
          AIProviderAdvancedSettings.maximumOutputTokenLimit,
          max(256, $0)
        )
      })
  }

  private var reasoningAccessibilityHint: String {
    reasoningSupport == .unsupported
      ? String(localized: "当前服务未声明推理调节能力")
      : String(localized: "实际支持范围取决于服务和模型")
  }

  private var proxyEnabledBinding: Binding<Bool> {
    Binding(
      get: { settings.proxyURL != nil },
      set: {
        settings.proxyURL = $0 ? (settings.proxyURL ?? "http://127.0.0.1:7890") : nil
      })
  }

  private var proxyURLBinding: Binding<String> {
    Binding(
      get: { settings.proxyURL ?? "" },
      set: {
        settings.proxyURL = $0.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      })
  }
}
