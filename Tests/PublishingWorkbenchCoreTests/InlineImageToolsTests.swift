import CoreGraphics
import Foundation
import ImageIO
import PublishingAICore
import PublishingDomainContracts
import PublishingMarkdownCore
import UniformTypeIdentifiers
import XCTest

@testable import PublishingWorkbenchCore

@MainActor
final class InlineImageToolsTests: XCTestCase {
  func testProcessUsesExplicitDraftAndAttachmentDespiteGlobalSelectionAndPreservesSharedSource()
    async throws
  {
    let store = try TestWorkbenchFactory.makeStore(prefix: "InlineImageExplicitScope")
    let directory = try temporaryDirectoryURL(prefix: "InlineImageBatch")
    defer { try? FileManager.default.removeItem(at: directory) }
    let sourceURL = directory.appendingPathComponent("shared.jpg")
    try writeTestImage(at: sourceURL)
    let originalBytes = try Data(contentsOf: sourceURL)
    let target = DraftAttachment(
      originalFilename: "target.jpg", relativePublishPath: "/images/target.jpg",
      repositoryPath: "static/images/target.jpg", byteSize: Int64(originalBytes.count),
      sourceFilePath: sourceURL.path)
    let sibling = DraftAttachment(
      originalFilename: "sibling.jpg", relativePublishPath: "/images/sibling.jpg",
      repositoryPath: "static/images/sibling.jpg", byteSize: Int64(originalBytes.count),
      sourceFilePath: sourceURL.path)
    let first = ArticleDraft(
      siteProfileID: store.activeProfile.id, title: "First",
      bodyMarkdown: "![target](/images/target.jpg)\n![sibling](/images/sibling.jpg)",
      attachments: [target, sibling])
    let second = makeDraft(store: store, title: "Second", filename: "second.png")
    store.setDrafts([first, second])
    store.setSelectedDraftID(second.id)

    XCTAssertTrue(store.processInlineImage(.optimizeJPEG, draftID: first.id, attachment: target))
    XCTAssertEqual(store.imageStore.imageBatchTaskOwner?.draftID, first.id)
    XCTAssertEqual(store.imageStore.imageBatchTaskOwner?.profileID, first.siteProfileID)
    for _ in 0..<250 where store.imageStore.isImageBatchProcessing {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(store.imageStore.isImageBatchProcessing)
    XCTAssertNil(store.imageStore.lastBatchFailure)
    let updated = try XCTUnwrap(store.draft(for: first.id))
    XCTAssertNotEqual(updated.attachments[0].sourceFilePath, sourceURL.path)
    XCTAssertEqual(updated.attachments[1].sourceFilePath, sourceURL.path)
    XCTAssertEqual(try Data(contentsOf: sourceURL), originalBytes)
    XCTAssertEqual(store.draft(for: second.id), second)
  }

  func testStaleAttachmentIsRejectedWithoutChangingDraft() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "InlineImageStale")
    let draft = makeDraft(store: store, title: "Stale", filename: "original.png")
    store.setDrafts([draft])
    var stale = draft.attachments[0]
    stale.repositoryPath = "static/images/moved.png"

    XCTAssertFalse(store.processInlineImage(.optimizeJPEG, draftID: draft.id, attachment: stale))
    XCTAssertFalse(
      store.updateInlineImageMetadata(draftID: draft.id, attachment: stale, altText: "ignored"))
    XCTAssertEqual(store.draft(for: draft.id)?.attachments[0].altText, "")
  }

  func testMetadataAndCoverChangeOnlyTheExplicitTarget() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "InlineImageTarget")
    let firstAttachment = DraftAttachment(
      originalFilename: "first.png", relativePublishPath: "/images/first.png",
      repositoryPath: "static/images/shared.png", altText: "old first")
    let secondAttachment = DraftAttachment(
      originalFilename: "second.png", relativePublishPath: "/images/second.png",
      repositoryPath: "static/images/shared.png", altText: "old second")
    let draft = ArticleDraft(
      siteProfileID: store.activeProfile.id, title: "Target",
      attachments: [firstAttachment, secondAttachment])
    store.setDrafts([draft])

    XCTAssertTrue(
      store.updateInlineImageMetadata(
        draftID: draft.id, attachment: firstAttachment, altText: "new first", setCover: true))
    let updated = try XCTUnwrap(store.draft(for: draft.id))
    XCTAssertEqual(updated.attachments.map(\.altText), ["new first", "old second"])
    XCTAssertEqual(updated.coverAttachmentID, firstAttachment.id)
    XCTAssertEqual(updated.attachments[1].repositoryPath, "static/images/shared.png")
  }

  func testCropCoverIsRejectedByInlineScope() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "InlineImageCoverScope")
    let draft = makeDraft(store: store, title: "Cover", filename: "cover.png")
    store.setDrafts([draft])

    XCTAssertFalse(
      store.processInlineImage(.cropCover16By9, draftID: draft.id, attachment: draft.attachments[0])
    )
    XCTAssertFalse(store.imageStore.isImageBatchProcessing)
  }

  func testImageActionsWithoutSelectionFailWithoutStartingWork() throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "ImageActionsEmptySelection")
    store.setDrafts([])
    store.setSelectedDraftID(nil)
    let actions: [() -> Void] = [
      store.imageStore.fillMissingImageMetadataForSelectedDraft,
      store.imageStore.optimizeSelectedDraftJPEGImages,
      store.imageStore.sanitizeSelectedDraftImagePrivacy,
      store.imageStore.convertSelectedDraftImagesToWebP,
      store.imageStore.optimizeSelectedDraftSVGImages,
      store.imageStore.resizeSelectedDraftLargeImages,
      store.imageStore.cropSelectedDraftCoverImageForSocialPreview,
    ]
    for action in actions {
      action()
      XCTAssertFalse(store.imageStore.isImageBatchProcessing)
      XCTAssertFalse(store.imageActionMessage?.isEmpty ?? true)
      XCTAssertTrue(store.drafts.isEmpty)
    }
  }

  func testEmptyBatchSelectionDoesNotTouchUnselectedDrafts() async throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "ImageActionsEmptyBatch")
    let draft = makeDraft(store: store, title: "Excluded", filename: "unavailable.png")
    store.setDrafts([draft])
    let selection: [UUID: Set<UUID>] = [draft.id: []]
    let actions: [() -> Void] = [
      {
        store.imageStore.sanitizeVisibleDraftImagePrivacy(includedAttachmentIDsByDraftID: selection)
      },
      {
        store.imageStore.optimizeVisibleDraftJPEGImages(includedAttachmentIDsByDraftID: selection)
      },
      {
        store.imageStore.convertVisibleDraftImagesToWebP(includedAttachmentIDsByDraftID: selection)
      },
      { store.imageStore.optimizeVisibleDraftSVGImages(includedAttachmentIDsByDraftID: selection) },
      { store.imageStore.resizeVisibleDraftLargeImages(includedAttachmentIDsByDraftID: selection) },
    ]
    for action in actions {
      action()
      for _ in 0..<100 where store.imageStore.isImageBatchProcessing {
        try await Task.sleep(for: .milliseconds(10))
      }
      XCTAssertFalse(store.imageStore.isImageBatchProcessing)
      XCTAssertEqual(store.draft(for: draft.id), draft)
    }
  }

  func testMissingInlineImageRejectsBeforeStartingAIRequest() async throws {
    let store = try TestWorkbenchFactory.makeStore(prefix: "InlineImageMissingAI")
    let draft = makeDraft(store: store, title: "Missing", filename: "missing.png")
    do {
      _ = try await store.aiStore.generateInlineImageAlt(
        draftID: draft.id, attachment: draft.attachments[0])
      XCTFail("A missing draft must not start an AI request")
    } catch InlineImageAltError.unavailable {
      XCTAssertFalse(InlineImageAltError.unavailable.localizedDescription.isEmpty)
    }
    XCTAssertFalse(InlineImageAltError.unsupported.localizedDescription.isEmpty)
    XCTAssertFalse(InlineImageAltError.invalidResponse.localizedDescription.isEmpty)
    XCTAssertNil(store.draft(for: draft.id))
  }

  private func makeDraft(store: WorkbenchStore, title: String, filename: String) -> ArticleDraft {
    let attachment = DraftAttachment(
      originalFilename: filename, relativePublishPath: "/images/\(filename)",
      repositoryPath: "static/images/\(filename)")
    return ArticleDraft(
      siteProfileID: store.activeProfile.id, title: title,
      bodyMarkdown: "![old](/images/\(filename))", attachments: [attachment])
  }

  private func writeTestImage(at url: URL) throws {
    let width = 360
    let height = 360
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for index in stride(from: 0, to: pixels.count, by: 4) {
      pixels[index] = 80
      pixels[index + 1] = 140
      pixels[index + 2] = 220
      pixels[index + 3] = 255
    }
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(
      destination, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
  }
}

private actor InlineImageAltTransport: AIChatTransport {
  private(set) var requests: [URLRequest] = []

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    requests.append(request)
    guard let url = request.url,
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else { throw URLError(.badURL) }
    let body = Data(
      #"{"choices":[{"message":{"role":"assistant","content":"suggested alt"}}]}"#.utf8)
    return (body, response)
  }

  func requestCount() -> Int { requests.count }
  func lastBody() -> Data? { requests.last?.httpBody }
}

@MainActor
final class InlineImageAltTests: XCTestCase {
  func testUnconfiguredProviderReportsMissingEndpointBeforeConsent() async throws {
    let transport = InlineImageAltTransport()
    let fixture = try makeFixture(transport: transport, supportedVision: true)
    defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
    var profile = fixture.store.activeProfile
    profile.aiProviderConfig = AIProviderConfig(preset: .custom, baseURL: "", model: "")
    fixture.store.updateActiveProfile(profile)
    let (draft, sourceDirectory) = try makeDraft(in: fixture.store)
    defer { try? FileManager.default.removeItem(at: sourceDirectory) }
    do {
      _ = try await fixture.store.generateInlineImageAlt(
        draftID: draft.id, attachment: draft.attachments[0])
      XCTFail("Missing endpoint must be reported before asking to authorize an empty destination")
    } catch AIConnectionTestError.missingBaseURL {
      let requestCount = await transport.requestCount()
      XCTAssertEqual(requestCount, 0)
    }
  }

  func testNoConsentFailsClosedBeforeOutboundRequest() async throws {
    let transport = InlineImageAltTransport()
    let fixture = try makeFixture(transport: transport, supportedVision: true)
    defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
    let (draft, sourceDirectory) = try makeDraft(in: fixture.store)
    defer { try? FileManager.default.removeItem(at: sourceDirectory) }

    do {
      _ = try await fixture.store.aiStore.generateInlineImageAlt(
        draftID: draft.id, attachment: draft.attachments[0])
      XCTFail("generation should require explicit consent")
    } catch {
      let requestCount = await transport.requestCount()
      XCTAssertEqual(requestCount, 0)
    }
  }

  func testUnsupportedVisionFailsBeforeOutboundRequest() async throws {
    let transport = InlineImageAltTransport()
    let fixture = try makeFixture(transport: transport, supportedVision: false)
    defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
    fixture.store.aiStore.grantAIDataSharingConsent(for: fixture.config, enablingRemoteAI: true)
    let (draft, sourceDirectory) = try makeDraft(in: fixture.store)
    defer { try? FileManager.default.removeItem(at: sourceDirectory) }

    do {
      _ = try await fixture.store.aiStore.generateInlineImageAlt(
        draftID: draft.id, attachment: draft.attachments[0])
      XCTFail("unsupported vision should fail closed")
    } catch InlineImageAltError.unsupported {
      let requestCount = await transport.requestCount()
      XCTAssertEqual(requestCount, 0)
    }
  }

  func testRevokingConsentBeforeGenerationStopsOutboundRequest() async throws {
    let transport = InlineImageAltTransport()
    let fixture = try makeFixture(transport: transport, supportedVision: true)
    defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
    fixture.store.aiStore.grantAIDataSharingConsent(for: fixture.config, enablingRemoteAI: true)
    fixture.store.aiStore.revokeAIDataSharingConsent()
    let (draft, sourceDirectory) = try makeDraft(in: fixture.store)
    defer { try? FileManager.default.removeItem(at: sourceDirectory) }

    do {
      _ = try await fixture.store.aiStore.generateInlineImageAlt(
        draftID: draft.id, attachment: draft.attachments[0])
      XCTFail("revoked consent should fail closed")
    } catch {
      let requestCount = await transport.requestCount()
      XCTAssertEqual(requestCount, 0)
    }
  }

  func testPayloadContainsOnlyOneImageAndSuggestionIsNotAutoApplied() async throws {
    let transport = InlineImageAltTransport()
    let fixture = try makeFixture(transport: transport, supportedVision: true)
    defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
    fixture.store.aiStore.grantAIDataSharingConsent(for: fixture.config, enablingRemoteAI: true)
    let (draft, sourceDirectory) = try makeDraft(in: fixture.store)
    defer { try? FileManager.default.removeItem(at: sourceDirectory) }
    let originalAlt = draft.attachments[0].altText

    let suggestion = try await fixture.store.aiStore.generateInlineImageAlt(
      draftID: draft.id, attachment: draft.attachments[0])

    XCTAssertEqual(suggestion, "suggested alt")
    XCTAssertEqual(fixture.store.draft(for: draft.id)?.attachments[0].altText, originalAlt)
    let bodyData = await transport.lastBody()
    let body = try XCTUnwrap(bodyData)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
    XCTAssertEqual(messages.count, 2)
    let userContent = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
    XCTAssertEqual(userContent.count, 2)
    XCTAssertEqual(userContent[0]["type"] as? String, "text")
    let languageIdentifier = Locale.preferredLanguages.first ?? "en"
    let language =
      Locale(identifier: "en").localizedString(forIdentifier: languageIdentifier)
      ?? languageIdentifier
    XCTAssertEqual(userContent[0]["text"] as? String, "Write the alt description in \(language).")
    XCTAssertEqual(userContent[1]["type"] as? String, "image_url")
    XCTAssertEqual(userContent.filter { $0["type"] as? String == "image_url" }.count, 1)
    XCTAssertFalse(String(data: body, encoding: .utf8)?.contains("article title") == true)
    XCTAssertFalse(String(data: body, encoding: .utf8)?.contains("other-image.png") == true)
  }

  func testCancellationAtTransportBoundaryDoesNotProduceSuggestion() async throws {
    let gate = AIChatRequestBoundaryGate()
    let transport = AIChatBoundaryCompleteTransport(dispatchGate: gate)
    let fixture = try makeFixture(transport: transport, supportedVision: true)
    defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
    fixture.store.aiStore.grantAIDataSharingConsent(for: fixture.config, enablingRemoteAI: true)
    let (draft, sourceDirectory) = try makeDraft(in: fixture.store)
    defer { try? FileManager.default.removeItem(at: sourceDirectory) }

    let task = Task {
      try await fixture.store.aiStore.generateInlineImageAlt(
        draftID: draft.id, attachment: draft.attachments[0])
    }
    try await gate.waitUntilEntered()
    task.cancel()
    await gate.release()
    do {
      _ = try await task.value
      XCTFail("cancelled generation should not return a suggestion")
    } catch is CancellationError {
      // Expected cancellation at the outbound boundary.
    } catch {
      // Authorization may surface cancellation as an unavailable request.
    }
    XCTAssertEqual(fixture.store.draft(for: draft.id)?.attachments[0].altText, "original alt")
  }

  func testSourceDriftAtTransportBoundaryRejectsSuggestion() async throws {
    let gate = AIChatRequestBoundaryGate()
    let transport = AIChatBoundaryCompleteTransport(dispatchGate: gate)
    let fixture = try makeFixture(transport: transport, supportedVision: true)
    defer { fixture.defaults.removePersistentDomain(forName: fixture.suiteName) }
    fixture.store.aiStore.grantAIDataSharingConsent(for: fixture.config, enablingRemoteAI: true)
    let (draft, sourceDirectory) = try makeDraft(in: fixture.store)
    defer { try? FileManager.default.removeItem(at: sourceDirectory) }

    let task = Task {
      try await fixture.store.aiStore.generateInlineImageAlt(
        draftID: draft.id, attachment: draft.attachments[0])
    }
    try await gate.waitUntilEntered()
    var changed = try XCTUnwrap(fixture.store.draft(for: draft.id))
    changed.bodyMarkdown = "changed while waiting"
    fixture.store.updateDraft(changed)
    await gate.release()
    do {
      _ = try await task.value
      XCTFail("source drift should reject the stale suggestion")
    } catch {
      // Expected stale baseline rejection.
    }
    XCTAssertEqual(fixture.store.draft(for: draft.id)?.attachments[0].altText, "original alt")
  }

  private func makeFixture(
    transport: any AIChatTransport, supportedVision: Bool
  ) throws -> (
    store: WorkbenchStore, config: AIProviderConfig, defaults: UserDefaults, suiteName: String
  ) {
    let suiteName = "InlineImageAltTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    let config = configuredAI(supportedVision: supportedVision)
    let store = WorkbenchStore(
      persistence: WorkbenchPersistence(
        fileURL: try temporaryPersistenceURL(prefix: "InlineImageAlt")),
      keychainTokenStore: .inMemoryAI(), repositoryTokenStore: .inMemoryRepository(),
      deploymentTokenStore: .inMemoryDeployment(),
      aiPublishingAssistantService: AIPublishingAssistantService(
        client: AIChatCompletionClient(transport: transport)),
      aiDataSharingConsentStore: AIDataSharingConsentStore(defaults: defaults))
    var profile = store.activeProfile
    profile.aiProviderConfig = config
    store.updateActiveProfile(profile)
    return (store, config, defaults, suiteName)
  }

  private func configuredAI(supportedVision: Bool) -> AIProviderConfig {
    var config = AIProviderConfig(
      preset: .custom, baseURL: "https://api.example.test/v1", model: "vision-test",
      requiresAPIKey: false)
    let key = AIProviderCapabilityCacheKey(config: config)
    let evidence = AIProviderCapabilityProbeEvidence(
      key: key, capability: .visionInput,
      outcome: supportedVision ? .supported : .unsupported,
      observedAt: Date(), expiresAt: Date().addingTimeInterval(300))
    config.capabilityProbeEvidence = [.visionInput: evidence]
    return config
  }

  private func makeDraft(in store: WorkbenchStore) throws -> (ArticleDraft, URL) {
    let directory = try temporaryDirectoryURL(prefix: "InlineImageAltSource")
    let sourceURL = directory.appendingPathComponent("other-image.png")
    let png = try XCTUnwrap(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
      ))
    try png.write(to: sourceURL)
    let attachment = DraftAttachment(
      originalFilename: "other-image.png", relativePublishPath: "/images/other-image.png",
      repositoryPath: "static/images/other-image.png", altText: "original alt",
      sourceFilePath: sourceURL.path)
    let draft = ArticleDraft(
      siteProfileID: store.activeProfile.id, title: "article title",
      bodyMarkdown: "![original alt](/images/other-image.png)", attachments: [attachment])
    store.setDrafts([draft])
    return (draft, directory)
  }
}

final class InlineImageLayoutIntegrationTests: XCTestCase {
  func testLayoutRemainsPreviewableAndReferencedAfterConversion() throws {
    let image = MarkdownImageSource(
      reference: "/images/a.png", altText: "a", widthPercent: 50, alignment: .right)
    let body = image.rendered()
    let plan = MarkdownInlineAttachmentPlanService.plan(in: body)
    XCTAssertEqual(plan.items.count, 1)
    XCTAssertEqual(plan.items.first?.kind, .image(reference: "/images/a.png", altText: "a"))
    let html = MarkdownHTMLRenderingService.renderPreviewBodyAllowingSanitizedHTML(body)
    XCTAssertTrue(html.contains("align=\"right\""))
    XCTAssertTrue(html.contains("width=\"50%\""))
    let service = SiteImageWorkbenchService()
    XCTAssertEqual(service.localMarkdownImagePathCounts(in: body), ["/images/a.png": 1])
    let converted = service.replaceMarkdownImagePath(
      in: body, oldPath: "/images/a.png", newPath: "/images/a.webp")
    XCTAssertEqual(MarkdownImageSource.parse(converted)?.reference, "/images/a.webp")
    XCTAssertEqual(MarkdownImageSource.parse(converted)?.widthPercent, 50)
  }

  func testMetadataEditsUpdateHTMLWithoutDroppingLayoutOrTitle() throws {
    let image = MarkdownImageSource(
      reference: "/a.png", altText: "old", title: "title", widthPercent: 75, alignment: .center)
    let attachment = DraftAttachment(
      originalFilename: "a.png", relativePublishPath: "/a.png", repositoryPath: "a.png")
    let draft = ArticleDraft(
      siteProfileID: UUID(), title: "Example", bodyMarkdown: image.rendered(),
      attachments: [attachment])
    let result = try XCTUnwrap(
      ImageMetadataEditingService().updating(
        draft: draft, attachmentID: attachment.id, altText: "a & b", caption: "", isCover: false))
    let edited = try XCTUnwrap(MarkdownImageSource.parse(result.draft.bodyMarkdown))
    XCTAssertEqual(edited.altText, "a & b")
    XCTAssertEqual(edited.title, image.title)
    XCTAssertEqual(edited.widthPercent, image.widthPercent)
    XCTAssertEqual(result.updatedMarkdownReferenceCount, 1)
  }
}
