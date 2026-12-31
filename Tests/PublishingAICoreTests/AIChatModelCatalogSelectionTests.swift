import Foundation
import XCTest

@testable import PublishingAICore

final class AIChatModelCatalogSelectionTests: XCTestCase {
  func testOpenAILegacySelectionsResolveWithoutRewritingProfilesOrManualModels() throws {
    var current = AIProviderConfig(preset: .openAICompatible)
    current.applyPresetDefaults()
    XCTAssertEqual(current.model, "gpt-6-luna")
    for id in ["gpt-4.1", "gpt-4.1-mini", "gpt-4.1-2025-04-14", "gpt-4.1-mini-2025-04-14"] {
      let original = AIProviderConfig(
        preset: .openAICompatible, baseURL: "https://API.OPENAI.COM:443/v1/", model: id,
        requiresAPIKey: true, advancedSettings: .init(systemPrompt: "fixture", temperature: 0.2))
      let restored = try JSONDecoder().decode(
        AIProviderConfig.self, from: JSONEncoder().encode(original))
      XCTAssertEqual(restored, original)
      XCTAssertEqual(restored.model, id)
      XCTAssertEqual(restored.normalizedModel, "gpt-6-luna")
      XCTAssertEqual(restored.capabilityCacheKey.model, "gpt-6-luna")
      for task in AIModelTaskKind.allCases {
        let routed = AIChatModelCatalog.config(for: task, baseConfig: restored)
        var expected = original
        expected.model = "gpt-6-luna"
        XCTAssertEqual(routed, expected, "\(id) \(task)")
        XCTAssertEqual(routed.dataSharingConsentIdentifier, original.dataSharingConsentIdentifier)
      }
      for grade in AIChatModelGrade.allCases {
        let view = AIChatModelSelectionPresentationService.presentation(
          grade: grade, selectedModel: id, config: current)
        XCTAssertEqual(view.activeModel, "gpt-6-luna")
        XCTAssertEqual(view.modelCandidates, ["gpt-6-luna"])
        XCTAssertEqual(view.canEditCustomModel, grade == .custom)
      }
      var manual = original
      manual.preset = .custom
      XCTAssertEqual(manual.normalizedRequestModel, id)
    }
    XCTAssertEqual(
      AIChatModelCatalog.model(for: .custom, config: current, currentModel: "gpt-6.1-terra"),
      "gpt-6.1-terra")
    for id in ["gpt-4.1-nano", "gpt-4.1-mini-2099-01-01", "user/gpt-4.1", "gpt-6.1-terra", ""] {
      current.model = id
      for grade in AIChatModelGrade.allCases {
        XCTAssertEqual(AIChatModelCatalog.model(for: grade, config: current, currentModel: id), id)
      }
    }
  }

  func testSameNamedLegacyModelsOutsideTheExactOpenAIOriginAreNotMigrated() {
    for address in [
      "https://api.openai.com:444/v1", "http://api.openai.com/v1", "https://api.openai.com/v1?",
      "https://api.openai.com/v1#note", "https://api.openai.com/V1", "https://api.openai.com/v1//",
      "https://user@api.openai.com/v1", "https://api.openai.com/%761", "https://api.openai.com:/v1",
      "https://api.openai.com.other.example/v1", "https://api.openai.com/proxy/v1", "",
    ] {
      let config = AIProviderConfig(
        preset: .openAICompatible, baseURL: address, model: "gpt-4.1-mini")
      XCTAssertEqual(config.normalizedRequestModel, "gpt-4.1-mini", address)
      XCTAssertEqual(
        AIChatModelCatalog.modelCandidates(activeModel: "gpt-4.1", config: config),
        ["gpt-4.1", "gpt-4.1-mini"], address)
    }
  }

  func testModelGradesAndTaskKindsExposeDistinctStablePickerValues() {
    let grades = AIChatModelGrade.allCases
    XCTAssertEqual(grades.map(\.id), grades.map(\.rawValue))
    XCTAssertEqual(Set(grades.map(\.title)).count, grades.count)
    XCTAssertTrue(grades.allSatisfy { !$0.title.isEmpty })

    let tasks = AIModelTaskKind.allCases
    XCTAssertEqual(tasks.map(\.id), tasks.map(\.rawValue))
    XCTAssertEqual(Set(tasks.map(\.displayName)).count, tasks.count)
    XCTAssertTrue(tasks.allSatisfy { !$0.displayName.isEmpty })
  }

  func testTaskGradesPreserveExplicitModelsAcrossProviderPresets() {
    for preset in AIProviderPreset.allCases {
      let config = AIProviderConfig(
        preset: preset,
        baseURL: preset.defaultBaseURL,
        model: "  user-selected-model  "
      )
      for task in AIModelTaskKind.allCases {
        let resolved = AIChatModelCatalog.config(for: task, baseConfig: config)
        XCTAssertEqual(resolved.normalizedModel, "user-selected-model", "\(preset) / \(task)")
        XCTAssertEqual(resolved.baseURL, config.baseURL)
      }
    }
  }

  func testCustomGatewaysDoNotReceiveInventedProviderModelNames() {
    for preset in AIProviderPreset.allCases where !preset.defaultModel.isEmpty {
      let config = AIProviderConfig(
        preset: preset,
        baseURL: "https://gateway.example.com/v1",
        model: preset.defaultModel
      )
      for task in [AIModelTaskKind.prePublishReview, .batchMetadataRepair] {
        XCTAssertEqual(
          AIChatModelCatalog.config(for: task, baseConfig: config).normalizedModel,
          preset.defaultModel,
          "\(preset) / \(task)"
        )
      }
    }
  }

  func testBundledDeepSeekGradesAndLegacyAliasesRemainAvailable() {
    for selectedModel in [AIProviderPreset.deepSeek.defaultModel, "deepseek-chat"] {
      let config = AIProviderConfig(
        preset: .deepSeek, baseURL: "https://API.DEEPSEEK.COM:443/", model: selectedModel
      )
      XCTAssertEqual(
        AIChatModelCatalog.config(for: .prePublishReview, baseConfig: config).normalizedModel,
        AIProviderPreset.deepSeekHighQualityModel
      )
      XCTAssertEqual(
        AIChatModelCatalog.config(for: .batchMetadataRepair, baseConfig: config).normalizedModel,
        AIProviderPreset.deepSeek.defaultModel
      )
    }
  }

  func testDifferentPathOnProviderHostPreservesConfiguredModel() {
    let config = AIProviderConfig(
      preset: .openAICompatible,
      baseURL: "https://api.openai.com/other-proxy/v1",
      model: AIProviderPreset.openAICompatible.defaultModel
    )
    XCTAssertEqual(
      AIChatModelCatalog.config(for: .prePublishReview, baseConfig: config).normalizedModel,
      config.normalizedModel
    )
  }

  func testGeminiDefaultsAndTaskCandidatesDoNotSelectRetiredModels() {
    var config = AIProviderConfig(preset: .gemini)
    config.applyPresetDefaults()
    XCTAssertEqual(config.normalizedModel, "gemini-3.6-flash")
    let candidates = AIChatModelCatalog.modelCandidates(activeModel: config.model, config: config)
    XCTAssertFalse(candidates.contains("gemini-1.5-pro"))
    XCTAssertFalse(candidates.contains("gemini-2.0-flash"))
    for task in AIModelTaskKind.allCases {
      XCTAssertEqual(
        AIChatModelCatalog.config(for: task, baseConfig: config).normalizedModel,
        config.normalizedModel
      )
    }
  }

  func testCustomGradeRemainsAnExplicitOverride() {
    var config = AIProviderConfig(preset: .gemini)
    config.applyPresetDefaults()
    XCTAssertEqual(
      AIChatModelCatalog.model(for: .custom, config: config, currentModel: " selected-model "),
      "selected-model"
    )
  }
}
