import PublishingAICore
import PublishingWorkbenchCore
import SwiftUI

/// Current-site sections embedded in the AI settings form; the shared connection editor owns the page.
struct AISiteSettingsView: View {
  let activeProfileBinding: Binding<SiteProfile>
  let connectionProfiles: [AIConnectionProfile]
  let selectedConnectionProfileID: Binding<UUID>
  let currentActionMessage: () -> String?
  let writingStyleArticles: [ArticleDraft]
  let writingStylePreview: AIWritingStyleProfilePreview?
  let isWritingStyleExtractionRunning: Bool
  let generateWritingStylePreview: (Set<UUID>) async -> AIWritingStyleProfilePreview?
  let applyWritingStylePreview: (AIWritingStyleProfilePreview) -> Bool
  let discardWritingStylePreview: () -> Void

  var body: some View {
    Group {
      AIConnectionProfilesSection(
        profiles: connectionProfiles,
        referencingSiteProfiles: [],
        selectedProfileID: selectedConnectionProfileID,
        createProfile: { _, _ in nil },
        deleteProfile: { _ in false },
        deletableProfiles: [],
        presentation: .siteSelection,
        currentSiteName: activeProfile.name,
        subsectionAnchor: .aiSiteConnection
      )

      AIWritingStyleScopeNotice(siteName: activeProfile.name)
      AIWritingStyleSection(
        siteProfileID: activeProfile.id,
        presetBinding: aiWritingStylePresetBinding,
        toneText: aiWritingStyleTextBinding(\.tone),
        audienceText: aiWritingStyleTextBinding(\.audience),
        summaryGuidanceText: aiWritingStyleTextBinding(\.summaryGuidance),
        tagGuidanceText: aiWritingStyleTextBinding(\.tagGuidance),
        seoGuidanceText: aiWritingStyleTextBinding(\.seoGuidance),
        preferredTerminologyText: aiWritingStyleTerminologyBinding(\.preferredTerminology),
        avoidedExpressionsText: aiWritingStyleTerminologyBinding(\.avoidedExpressions),
        exemplarArticleIDs: aiWritingStyleExemplarBinding,
        eligibleArticles: writingStyleArticles,
        initialPreview: writingStylePreview,
        isExtracting: isWritingStyleExtractionRunning,
        generatePreview: generateWritingStylePreview,
        applyPreview: applyWritingStylePreview,
        discardPreview: discardWritingStylePreview,
        currentActionMessage: currentActionMessage
      )
    }
  }

  private var activeProfile: SiteProfile {
    activeProfileBinding.wrappedValue
  }

  private var aiWritingStylePresetBinding: Binding<AIWritingStylePreset> {
    Binding(
      get: { activeProfileBinding.wrappedValue.resolvedAIWritingStyle.preset },
      set: { preset in
        var profile = activeProfileBinding.wrappedValue
        var style = profile.resolvedAIWritingStyle
        style.applyPreset(preset)
        profile.resolvedAIWritingStyle = style
        activeProfileBinding.wrappedValue = profile
      }
    )
  }

  private func aiWritingStyleTextBinding(_ keyPath: WritableKeyPath<AIWritingStyleConfig, String>)
    -> Binding<String>
  {
    Binding(
      get: { activeProfileBinding.wrappedValue.resolvedAIWritingStyle[keyPath: keyPath] },
      set: { value in
        var profile = activeProfileBinding.wrappedValue
        var style = profile.resolvedAIWritingStyle
        style.preset = .custom
        style[keyPath: keyPath] = value
        profile.resolvedAIWritingStyle = style
        activeProfileBinding.wrappedValue = profile
      }
    )
  }

  private func aiWritingStyleTerminologyBinding(
    _ keyPath: WritableKeyPath<AIWritingStyleConfig, [String]>
  ) -> Binding<String> {
    Binding(
      get: {
        activeProfileBinding.wrappedValue.resolvedAIWritingStyle[keyPath: keyPath].joined(
          separator: "\n")
      },
      set: { value in
        var profile = activeProfileBinding.wrappedValue
        var style = profile.resolvedAIWritingStyle
        style.preset = .custom
        style[keyPath: keyPath] = value.components(separatedBy: .newlines)
        profile.resolvedAIWritingStyle = style
        activeProfileBinding.wrappedValue = profile
      }
    )
  }

  private var aiWritingStyleExemplarBinding: Binding<Set<UUID>> {
    Binding(
      get: { Set(activeProfileBinding.wrappedValue.resolvedAIWritingStyle.exemplarArticleIDs) },
      set: { ids in
        var profile = activeProfileBinding.wrappedValue
        var style = profile.resolvedAIWritingStyle
        style.exemplarArticleIDs = Array(ids).sorted { $0.uuidString < $1.uuidString }
        style.normalizeWhitespace()
        profile.resolvedAIWritingStyle = style
        activeProfileBinding.wrappedValue = profile
      }
    )
  }
}

private struct AIWritingStyleScopeNotice: View {
  let siteName: String

  var body: some View {
    Section {
      Label(
        "写作偏好只应用于当前站点“\(siteName)”。修改语气、受众和 SEO 指引不会改动共享的连接档案。",
        systemImage: "text.quote"
      )
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      .accessibilityIdentifier("settings-ai-writing-style-current-site-scope")
      .settingsSubsectionAnchor(.aiWritingStyle)
    }
  }
}
