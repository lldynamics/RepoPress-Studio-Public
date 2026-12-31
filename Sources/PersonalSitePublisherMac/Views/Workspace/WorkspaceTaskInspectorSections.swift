import AppKit
import PublishingDomainContracts
import PublishingWorkbenchCore
import SwiftUI

private struct WorkspaceTaskSEOPresentationKey: Hashable {
  let draftID: UUID
  let editorMetadataRevision: UInt64
  let updatedAt: Date
  let profile: SiteProfile
  let repositoryReportRevision: UUID
  let cachedSnapshotSignature: String?
  let cachedSnapshotDate: Date?
  let maintenanceSnapshotDate: Date?
  let actionMessage: String?
}

extension WorkspaceTaskSEOPreferenceControls {
  init(draft: ArticleDraft, presentation: WorkbenchSEOInspectorPresentation, store: WorkbenchStore)
  {
    let profileID = store.profile(for: draft).id
    self.init(
      themeProvidesTitleH1: Binding(
        get: { store.profile(for: draft).themeProvidesTitleH1 },
        set: { store.setSEOThemeProvidesTitleH1($0, forProfileID: profileID) }),
      duplicateTitleWarning: Binding(
        get: { store.profile(for: draft).resolvedWarnsWhenBodyH1DuplicatesTitle },
        set: { store.setH1DuplicateWarning($0, forProfileID: profileID) }),
      defaultSocialImagePath: Binding(
        get: { store.profile(for: draft).defaultSocialImagePath ?? "" },
        set: { store.setSEODefaultSocialImagePath($0, forProfileID: profileID) }),
      defaultSocialImageAltText: Binding(
        get: { store.profile(for: draft).defaultSocialImageAltText ?? "" },
        set: { store.setSEODefaultSocialImageAltText($0, forProfileID: profileID) }),
      noIndividualImage: Binding(
        get: {
          store.profile(for: draft).seoArticleSocialImageIntent(for: draft.id)
            == .noIndividualImage
        },
        set: {
          store.setSEOArticleSocialImageIntent(
            $0 ? .noIndividualImage : nil, draftID: draft.id, profileID: profileID)
        }),
      resolutionName: presentation.themeTitleH1Resolution.workbenchLocalizedDisplayName,
      resolutionSourceName: presentation.themeTitleH1Resolution.source.workbenchLocalizedDisplayName
    )
  }
}
struct WorkspaceTaskSEOSection: View {
  private enum SocialPreviewSubtab: String, CaseIterable, Identifiable {
    case cards, readiness, shareCopy
    var id: String { rawValue }
  }

  @Binding var draft: ArticleDraft
  @AppStorage("writing.refreshSocial") private var autoRefresh = false
  @State private var enlarged = false
  let store: WorkbenchStore
  @Environment(\.showPublishChecks) private var showPublishChecks
  @StateObject private var seoObservation: WorkbenchSEOInspectorFeatureFacade
  @State private var presentation: WorkbenchSEOInspectorPresentation?
  @State private var presentationErrorMessage: String?
  @State private var showsSocialPreview = true
  @State private var showsSiteSEODefaults = false
  @State private var selectedSocialSubtab: SocialPreviewSubtab = .cards
  @State private var showsFrontMatter = false

  init(draft: Binding<ArticleDraft>, store: WorkbenchStore) {
    _draft = draft
    self.store = store
    _seoObservation = StateObject(wrappedValue: WorkbenchSEOInspectorFeatureFacade(store: store))
  }
  var body: some View {
    Group {
      if let presentation, presentation.draftID == draft.id {
        content(presentation)
      } else if let presentationErrorMessage {
        AccessibleStatusMessage(message: presentationErrorMessage, severity: .warning)
      } else {
        HStack(spacing: 8) {
          ProgressView()
            .controlSize(.small)
          Text("正在准备 SEO 检查…")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
      }
    }
    .task(id: presentationKey) { await refreshPresentation() }
  }
  private func content(_ presentation: WorkbenchSEOInspectorPresentation) -> some View {
    let report = presentation.report
    let snapshot = presentation.socialPreviewSnapshot
    let cachePresentation = presentation.cachePresentation
    let countText = WorkspaceTaskInspectorPresentation.seoCharacterCountText

    return VStack(alignment: .leading, spacing: 14) {
      InspectorSection("SEO 摘要") {
        InspectorStatRow(
          title: "状态", value: report.statusTitle, systemImage: "chart.bar.doc.horizontal")
        InspectorStatRow(
          title: "标题", value: countText(report.titleCharacterCount), systemImage: "doc.plaintext")
        InspectorStatRow(
          title: "摘要", value: countText(report.summaryCharacterCount), systemImage: "text.alignleft"
        )
        InspectorStatRow(title: "H1", value: "\(report.h1Count)", systemImage: "number")
        HStack {
          Button {
            store.refreshSEOSocialPreview(for: draft)
          } label: {
            Label(cachePresentation.manualRefreshTitle, systemImage: "arrow.clockwise")
          }
        }
        .controlSize(.small)
        Toggle("停笔后刷新分享预览", isOn: $autoRefresh)
          .font(.workbenchMetadata)
          .onChange(of: autoRefresh) { _, enabled in
            if enabled && cachePresentation.needsManualRefresh {
              store.refreshSEOSocialPreview(for: draft)
            }
          }
        Label(cachePresentation.message, systemImage: cachePresentation.state.systemImage)
          .font(.workbenchMetadata)
          .foregroundStyle(
            cachePresentation.needsManualRefresh
              ? WorkbenchTheme.warning : WorkbenchTheme.secondaryText
          )
      }

      InspectorDisclosureSection(
        "社交预览",
        detail: socialPreviewDetail(snapshot),
        isExpanded: $showsSocialPreview
      ) {
        if let snapshot {
          let imagePresentation = WorkspaceTaskInspectorPresentation.socialImagePresentation(
            imagePath: snapshot.imagePath,
            imageDimensions: snapshot.imageDimensions
          )
          if cachePresentation.state == .stale {
            Label("上次预览，刷新后再核对图片", systemImage: "clock").font(.workbenchMetadata)
          } else {
            WorkspaceTaskSEOSocialImageSummary(
              value: imagePresentation.value,
              warning: imagePresentation.warning,
              sourceName: snapshot.imageSource.workbenchLocalizedDisplayName
            )
            if imagePresentation.warning != nil && !store.privateContentDisplay(for: draft).isMasked
            {
              ArticleCoverPicker(draft: $draft) { store.refreshSEOSocialPreview(for: draft) }
            }
          }
          Button("放大分享预览") { enlarged = true }
            .sheet(isPresented: $enlarged) {
              VStack {
                Button("关闭") { enlarged = false }.keyboardShortcut(.cancelAction)
                ScrollView {
                  ForEach(snapshot.cards) { card in
                    socialPreviewCard(card)
                  }
                }
              }.padding().frame(width: 650, height: 540)
            }
          Text(snapshot.canonicalURLText)
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .workbenchTruncatedIdentity(snapshot.canonicalURLText, lineLimit: 2)

          if WorkbenchTextScale.current > 1.15 {
            WorkbenchScaledMenuPicker(
              title: String(localized: "社交预览"),
              selection: Binding(
                get: { selectedSocialSubtab.rawValue },
                set: {
                  if let tab = SocialPreviewSubtab(rawValue: $0) { selectedSocialSubtab = tab }
                }
              ),
              options: [
                .init(value: SocialPreviewSubtab.cards.rawValue, title: String(localized: "卡片预览")),
                .init(
                  value: SocialPreviewSubtab.readiness.rawValue, title: String(localized: "平台就绪度")),
                .init(
                  value: SocialPreviewSubtab.shareCopy.rawValue, title: String(localized: "分享文案")),
              ],
              accessibilityIdentifier: "workspace-inspector-social-subtab"
            )
          } else {
            Picker("社交预览", selection: $selectedSocialSubtab) {
              Text("卡片预览").tag(SocialPreviewSubtab.cards)
              Text("平台就绪度").tag(SocialPreviewSubtab.readiness)
              Text("分享文案").tag(SocialPreviewSubtab.shareCopy)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("社交预览")
          }

          switch selectedSocialSubtab {
          case .cards:
            ForEach(snapshot.cards) { card in
              VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
                socialPreviewCard(card)
              }
            }
          case .readiness:
            socialPreviewReadinessSection(snapshot)
          case .shareCopy:
            socialShareCopySection(snapshot.socialShareCopyItems)
          }
        } else {
          Text("还没有社交预览快照。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
      }

      if !prioritizesSocialPreviewForScreenshot {
        InspectorSection("SEO 建议") {
          if report.findings.isEmpty {
            Label("未发现 SEO 问题", systemImage: "checkmark.seal")
              .font(.workbenchMetadata)
              .foregroundStyle(WorkbenchTheme.success)
          } else {
            PublishChecksLink(
              summary: String(localized: "\(report.findings.count) 项 SEO 建议"),
              action: showPublishChecks
            )
          }
        }
      }

      InspectorDisclosureSection(
        "站点 SEO 默认设置",
        detail: presentation.themeTitleH1Resolution.workbenchLocalizedDisplayName,
        isExpanded: $showsSiteSEODefaults
      ) {
        WorkspaceTaskSEOPreferenceControls(draft: draft, presentation: presentation, store: store)
      }

      InspectorFrontMatterPreviewSection(
        frontMatterPreview: report.frontMatterPreview,
        isExpanded: $showsFrontMatter
      )

      if let message = presentation.actionMessage {
        actionMessage(message)
      }
    }
  }
  private var presentationKey: WorkspaceTaskSEOPresentationKey {
    let cachedSnapshot = seoObservation.socialPreviewSnapshot(for: draft)
    return WorkspaceTaskSEOPresentationKey(
      draftID: draft.id,
      editorMetadataRevision: draft.editorMetadataRevision,
      updatedAt: draft.updatedAt,
      profile: store.profile(for: draft),
      repositoryReportRevision: store.repositoryReportRevision,
      cachedSnapshotSignature: cachedSnapshot?.signature,
      cachedSnapshotDate: cachedSnapshot?.generatedAt,
      maintenanceSnapshotDate: seoObservation.maintenanceSnapshotDate,
      actionMessage: seoObservation.actionMessage
    )
  }

  @MainActor
  private func refreshPresentation() async {
    let expectedKey = presentationKey
    presentationErrorMessage = nil
    do {
      try await Task.sleep(for: .milliseconds(180))
      try Task.checkCancellation()
      let candidate = try await store.seoInspectorPresentation(for: draft)
      guard !Task.isCancelled,
        presentationKey == expectedKey,
        candidate.draftID == draft.id
      else { return }
      presentation = candidate
      if autoRefresh && candidate.cachePresentation.needsManualRefresh {
        try await Task.sleep(for: .milliseconds(650))
        guard !Task.isCancelled, expectedKey == presentationKey,
          draft.id == candidate.draftID, store.activeProfileID == draft.siteProfileID
        else { return }
        store.refreshSEOSocialPreview(for: draft)
      }
    } catch is CancellationError {
      return
    } catch {
      guard !Task.isCancelled, presentationKey == expectedKey else { return }
      presentation = nil
      presentationErrorMessage = error.localizedDescription
    }
  }

  private var prioritizesSocialPreviewForScreenshot: Bool {
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      ScreenshotDemoDataService.isEnabledFromEnvironment
        && ScreenshotDemoDataService.requestedSurfaceFromEnvironment == .seoSocialPreview
    #else
      false
    #endif
  }

  private func socialPreviewDetail(_ snapshot: SEOSocialPreviewSnapshot?) -> String {
    guard let snapshot else { return "未生成" }
    return "\(snapshot.cards.count) 张卡片"
  }

  private func socialPreviewCard(_ card: SEOSocialPreviewCard) -> some View {
    WorkspaceSocialPreviewCard(
      card: card, imagePath: socialPreviewImageFilePath(card), revision: draft.updatedAt)
  }

  private func socialPreviewImageFilePath(_ card: SEOSocialPreviewCard) -> String? {
    guard let imagePath = card.imagePath?.nilIfEmpty else { return nil }
    // Only render a source image already attached to this draft. Metadata may
    // contain arbitrary paths, which must not make the inspector read local files.
    return draft.attachments.first(where: { $0.relativePublishPath == imagePath })?.sourceFilePath
  }

  private func socialPreviewReadinessSection(_ snapshot: SEOSocialPreviewSnapshot) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(snapshot.platformReadiness) { item in
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: item.status.systemImage)
            .foregroundStyle(socialPreviewReadinessForeground(item.status))
            .frame(width: 16)
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(item.kind.localizedDisplayName)
                .font(.workbenchMetadata.weight(.semibold))
              Text(item.status.localizedDisplayName)
                .font(.workbenchMetadata.weight(.medium))
                .foregroundStyle(socialPreviewReadinessForeground(item.status))
            }
            Text(item.message)
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(2)
          }
          Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.kind.localizedDisplayName)：\(item.status.localizedDisplayName)")
        .accessibilityValue(item.message)
      }
    }
    .padding(WorkbenchSpacing.control)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
  }

  private func socialShareCopySection(_ items: [SEOSocialShareCopyItem]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(items) { item in
        VStack(alignment: .leading, spacing: 5) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(item.kind.localizedDisplayName, systemImage: item.kind.systemImage)
              .font(.workbenchMetadata.weight(.semibold))
            Spacer()
            WorkbenchFeedbackButton {
              copy(
                item.clipboardText,
                message: String(
                  format: String(localized: "已复制 %@ 分享文案。"),
                  item.kind.localizedDisplayName
                )
              )
            } label: { feedback in
              WorkbenchCopyIcon(feedback: feedback)
                .foregroundStyle(feedback.succeeded ? WorkbenchTheme.success : Color.primary)
            }
            .id(draft.id)
            .buttonStyle(.borderless)
            .help("复制分享文案")
            .accessibilityLabel("复制分享文案")
            .accessibilityValue(item.kind.localizedDisplayName)
          }

          Text(item.title)
            .font(.workbenchMetadata)
            .workbenchTruncatedTitle(item.title, lineLimit: 2)
          Text(item.body)
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .lineLimit(3)
          Text(item.urlText)
            .font(.workbenchMetadata.monospaced())
            .foregroundStyle(.workbenchSecondary)
            .workbenchTruncatedIdentity(item.urlText)
          if !item.hashtagText.isEmpty {
            Text(item.hashtagText)
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(1)
          }
        }
        .padding(WorkbenchSpacing.control)
        .background(
          WorkbenchBackgroundStyle.card,
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
      }
    }
    .padding(WorkbenchSpacing.control)
    .background(
      WorkbenchBackgroundStyle.card,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
  }

  private func socialPreviewReadinessForeground(_ status: SEOSocialPreviewReadinessStatus) -> Color
  {
    switch status {
    case .ready:
      return WorkbenchTheme.success
    case .warning:
      return WorkbenchTheme.warning
    case .missing:
      return WorkbenchTheme.risk
    }
  }

  private func copy(_ value: String, message: String) -> Bool {
    ClipboardWriter.copy(value, successMessage: message) { message, status in
      store.setPublishActionMessage(message, status: status)
    }
  }
}

struct PublishChecksLink: View {
  let summary: String
  let action: (@MainActor () -> Void)?

  var body: some View {
    HStack(spacing: 8) {
      Text(summary)
        .font(.workbenchMetadata.monospacedDigit())
        .foregroundStyle(.workbenchSecondary)
      Spacer(minLength: 8)
      if let action {
        Button("在发布检查中查看") { action() }
          .buttonStyle(.link)
          .font(.workbenchMetadata)
          .accessibilityIdentifier("inspector-open-publish-checks")
      }
    }
  }
}

struct WorkspaceTaskChecksState {
  let issues: [PreflightIssue]
  let publicRisk: PublicRiskSummary
  let deploymentStatus: DeploymentStatusSnapshot?
  let deploymentSourceContext: DeploymentSourceContext?

  var errorCount: Int {
    issues.filter { $0.severity == .error }.count
  }

  var warningCount: Int {
    issues.filter { $0.severity == .warning }.count
  }
}

struct WorkspaceTaskChecksActions {
  let rerunPreflight: () -> Void
}
