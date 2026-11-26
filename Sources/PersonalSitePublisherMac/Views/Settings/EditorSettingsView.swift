import SwiftUI

/// Application-wide editor preferences.
///
/// The single complete editor appearance surface. The Aa toolbar button opens
/// this page, while writing modes remain in the editor's focus menu.
struct EditorSettingsView: View {
  @AppStorage(MarkdownEditorComfortPreferences.liveBlockPreviewsEnabledKey)
  private var liveBlockPreviewsEnabled = false
  @AppStorage(MarkdownEditorComfortPreferences.bodyFontStyleKey)
  private var bodyFontStyleRawValue = MarkdownEditorBodyFontStyle.defaultStyle.rawValue
  @AppStorage(MarkdownEditorComfortPreferences.fontSizeKey)
  private var fontSize = MarkdownEditorComfortConfiguration.defaultFontSize
  @AppStorage(MarkdownEditorComfortPreferences.lineSpacingKey)
  private var lineSpacing = MarkdownEditorComfortConfiguration.defaultLineSpacing
  @AppStorage(MarkdownEditorComfortPreferences.bodyWidthKey)
  private var bodyWidth = MarkdownEditorComfortConfiguration.defaultBodyWidth
  @AppStorage(MarkdownEditorComfortPreferences.spellCheckEnabledKey)
  private var isSpellCheckEnabled = MarkdownEditorComfortConfiguration.defaultSpellCheckEnabled
  @AppStorage(MarkdownEditorComfortPreferences.warmPaperBackgroundEnabledKey)
  private var isWarmPaperBackgroundEnabled = MarkdownEditorComfortConfiguration
    .defaultWarmPaperBackgroundEnabled
  @AppStorage(MarkdownEditorComfortPreferences.automaticPairingEnabledKey)
  private var isAutomaticPairingEnabled = MarkdownEditorComfortConfiguration
    .defaultAutomaticPairingEnabled
  @AppStorage(MarkdownEditorComfortPreferences.realtimeAnalysisEnabledKey)
  private var isRealtimeAnalysisEnabled = MarkdownEditorComfortConfiguration
    .defaultRealtimeAnalysisEnabled

  var body: some View {
    Form {
      typographySection
      assistanceSection
      automationSection
      EditorArticleDefaultsSection()
    }
    .formStyle(.grouped)
    .padding(WorkbenchSpacing.content)
    .reportSettingsPreferenceChanges([
      String(liveBlockPreviewsEnabled), bodyFontStyleRawValue, String(fontSize),
      String(lineSpacing), String(bodyWidth), String(isSpellCheckEnabled),
      String(isWarmPaperBackgroundEnabled), String(isAutomaticPairingEnabled),
      String(isRealtimeAnalysisEnabled),
    ])
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("editor-settings")
  }

  private var selectedBodyFontStyle: MarkdownEditorBodyFontStyle {
    MarkdownEditorBodyFontStyle.resolved(rawValue: bodyFontStyleRawValue)
  }

  private var typographySection: some View {
    Section {
      typographyPreviewCard

      Picker("正文字体", selection: $bodyFontStyleRawValue) {
        ForEach(MarkdownEditorBodyFontStyle.allCases) { style in
          Text(style.title).tag(style.rawValue)
        }
      }
      .pickerStyle(.segmented)
      .help("代码与代码块始终使用等宽字体。")
      .accessibilityIdentifier("editor-body-font-style")
      .settingsControlAnchor(.editorBodyFont)

      preferenceSlider(
        title: "字号",
        value: $fontSize,
        range: MarkdownEditorComfortConfiguration.fontSizeRange,
        step: 1,
        defaultValue: MarkdownEditorComfortConfiguration.defaultFontSize,
        formattedValue: "\(Int(fontSize)) pt",
        accessibilityIdentifier: "editor-font-size"
      )
      .settingsControlAnchor(.editorFontSize)

      preferenceSlider(
        title: "行距",
        value: $lineSpacing,
        range: MarkdownEditorComfortConfiguration.lineSpacingRange,
        step: 1,
        defaultValue: MarkdownEditorComfortConfiguration.defaultLineSpacing,
        formattedValue: "\(Int(lineSpacing)) pt",
        accessibilityIdentifier: "editor-line-spacing"
      )
      .settingsControlAnchor(.editorLineSpacing)

      preferenceSlider(
        title: "正文宽度",
        value: $bodyWidth,
        range: MarkdownEditorComfortConfiguration.bodyWidthRange,
        step: 20,
        defaultValue: MarkdownEditorComfortConfiguration.defaultBodyWidth,
        formattedValue: "\(Int(bodyWidth)) pt",
        accessibilityIdentifier: "editor-body-width"
      )
      .settingsControlAnchor(.editorBodyWidth)
    } header: {
      Text("文字与版式")
        .settingsSubsectionAnchor(.editorTypography)
    }
  }

  private var assistanceSection: some View {
    Section {
      preferenceToggle(
        title: "拼写检查",
        detail: String(localized: "在编辑器中使用 macOS 的连续拼写检查。"),
        isOn: $isSpellCheckEnabled,
        showsDetail: false,
        accessibilityIdentifier: "editor-spell-check"
      )
      .settingsControlAnchor(.editorSpellCheck)
      preferenceToggle(
        title: "柔和纸张背景",
        detail: String(localized: "为编辑器使用自适应的暖白或暖黑背景。"),
        isOn: $isWarmPaperBackgroundEnabled,
        showsDetail: false,
        accessibilityIdentifier: "editor-warm-paper-background"
      )
      .settingsControlAnchor(.editorWarmPaperBackground)
      preferenceToggle(
        title: "自动补全括号、引号与代码标记",
        detail: String(localized: "输入左侧符号时自动补全右侧符号；可随时撤销。"),
        isOn: $isAutomaticPairingEnabled,
        showsDetail: false,
        accessibilityIdentifier: "editor-automatic-pairing"
      )
      .settingsControlAnchor(.editorAutomaticPairing)
    } header: {
      Text("编辑辅助")
        .settingsSubsectionAnchor(.editorAssistance)
    }
  }

  private var automationSection: some View {
    Group {
      Section {
        preferenceToggle(
          title: LocalizedStringKey("局部渲染预览"),
          detail: String(localized: "离开表格、图表或公式后显示预览，点击即可编辑源码；短代码仅显示摘要。"),
          isOn: $liveBlockPreviewsEnabled,
          accessibilityIdentifier: "editor-live-block-previews"
        )
        .settingsControlAnchor(.editorLiveBlockPreviews)
        preferenceToggle(
          title: LocalizedStringKey("实时分析正文诊断与大纲"),
          detail: String(localized: "输入正文时自动更新诊断和文章大纲；关闭后仍可手动打开并分析。"),
          isOn: $isRealtimeAnalysisEnabled,
          accessibilityIdentifier: "editor-realtime-analysis"
        )
        .settingsControlAnchor(.editorRealtimeAnalysis)
      } header: {
        Text("自动化")
          .settingsSubsectionAnchor(.editorAutomation)
      }

      Section {
        Button("恢复编辑器默认") {
          resetDefaults()
        }
        .accessibilityIdentifier("editor-reset-defaults")
      }
    }
  }

  private func preferenceSlider(
    title: LocalizedStringKey,
    value: Binding<Double>,
    range: ClosedRange<Double>,
    step: Double,
    defaultValue: Double,
    formattedValue: String,
    accessibilityIdentifier: String
  ) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center) {
        Text(title)

        if value.wrappedValue != defaultValue {
          Button {
            value.wrappedValue = defaultValue
          } label: {
            Image(systemName: "arrow.counterclockwise")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .padding(2)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .help("恢复默认值 \(Int(defaultValue)) pt")
          .accessibilityLabel(
            Text(
              String(
                format: String(localized: "恢复默认值 %lld pt"),
                Int64(defaultValue)
              )
            )
          )
        }

        Spacer()

        Text(formattedValue)
          .foregroundStyle(.workbenchSecondary)
          .monospacedDigit()
      }

      Slider(value: value, in: range, step: step)
        .accessibilityLabel(Text(title))
        .accessibilityValue(formattedValue)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
  }

  private func preferenceToggle(
    title: LocalizedStringKey,
    detail: String,
    isOn: Binding<Bool>,
    showsDetail: Bool = true,
    accessibilityIdentifier: String
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Toggle(title, isOn: isOn)
        .accessibilityHint(detail)
        .accessibilityIdentifier(accessibilityIdentifier)

      if showsDetail {
        Text(detail)
          .font(.workbenchSupporting)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityHidden(true)
      }
    }
  }

  private var typographyPreviewCard: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Label("实时版式预览", systemImage: "text.alignleft")
          .font(.workbenchMetadata.weight(.semibold))
          .foregroundStyle(.workbenchSecondary)
        Spacer()
        Text("\(Int(fontSize)) pt · 行距 +\(Int(lineSpacing)) · 宽 \(Int(bodyWidth)) pt")
          .font(.workbenchMetadata.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
      }

      VStack(alignment: .leading, spacing: CGFloat(lineSpacing) + 2) {
        Text("山中何所有，岭上多白云。")
          .font(previewBodyFont(pointSize: fontSize + 2, weight: .semibold))
          .foregroundStyle(.primary)

        Text("只可自怡悦，不堪持赠君。在 RepoPress Studio 中，正文排版兼顾中西文混排、舒适行宽与段落呼吸感。")
          .font(previewBodyFont(pointSize: fontSize))
          .foregroundStyle(.primary)
          .lineSpacing(CGFloat(lineSpacing))
          .fixedSize(horizontal: false, vertical: true)

        HStack(spacing: WorkbenchSpacing.icon) {
          Text("代码示例:")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          Text("echo \"Hello, Markdown!\"")
            .font(previewMonospacedFont(pointSize: max(11, fontSize - 2)))
            .padding(.horizontal, WorkbenchSpacing.icon)
            .padding(.vertical, 2)
            .background(
              Color.primary.opacity(0.06),
              in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
            )
        }
      }
      .padding(WorkbenchSpacing.card)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        isWarmPaperBackgroundEnabled
          ? Color(nsColor: NSColor(calibratedRed: 0.98, green: 0.96, blue: 0.92, alpha: 1.0))
          : Color(nsColor: .controlBackgroundColor),
        in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
      )
      .overlay(
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .stroke(Color.primary.opacity(0.08), lineWidth: 1)
      )
    }
    .padding(.vertical, WorkbenchSpacing.tight)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("正文排版实时预览")
    .accessibilityIdentifier("editor-typography-live-preview")
  }

  private func previewBodyFont(pointSize: Double, weight: Font.Weight = .regular) -> Font {
    .system(
      size: CGFloat(pointSize),
      weight: weight,
      design: selectedBodyFontStyle.previewDesign
    )
  }

  private func previewMonospacedFont(pointSize: Double) -> Font {
    .system(size: CGFloat(pointSize), design: .monospaced)
  }

  private func resetDefaults() {
    liveBlockPreviewsEnabled = false
    bodyFontStyleRawValue = MarkdownEditorBodyFontStyle.defaultStyle.rawValue
    fontSize = MarkdownEditorComfortConfiguration.defaultFontSize
    lineSpacing = MarkdownEditorComfortConfiguration.defaultLineSpacing
    bodyWidth = MarkdownEditorComfortConfiguration.defaultBodyWidth
    isSpellCheckEnabled = MarkdownEditorComfortConfiguration.defaultSpellCheckEnabled
    isWarmPaperBackgroundEnabled =
      MarkdownEditorComfortConfiguration.defaultWarmPaperBackgroundEnabled
    isAutomaticPairingEnabled = MarkdownEditorComfortConfiguration.defaultAutomaticPairingEnabled
    isRealtimeAnalysisEnabled =
      MarkdownEditorComfortConfiguration
      .defaultRealtimeAnalysisEnabled
  }
}
