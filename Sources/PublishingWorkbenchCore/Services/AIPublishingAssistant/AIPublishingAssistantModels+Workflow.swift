import Foundation
import PublishingAICore
import PublishingPreviewCore

public struct AIPublishingWorkflowContext: Sendable {
  public var publishPreview: LocalPublishPreview?
  public var localSitePreviewPlan: LocalSitePreviewPlan?
  public var imageReport: ImageWorkbenchReport?

  public init(
    publishPreview: LocalPublishPreview? = nil,
    localSitePreviewPlan: LocalSitePreviewPlan? = nil,
    imageReport: ImageWorkbenchReport? = nil
  ) {
    self.publishPreview = publishPreview
    self.localSitePreviewPlan = localSitePreviewPlan
    self.imageReport = imageReport
  }
}

public struct AIPublishingChatReplyStream: Sendable {
  public var initialMessage: AIPublishingChatMessage
  public var updates: AsyncThrowingStream<AIChatStreamUpdate, Error>

  public init(
    initialMessage: AIPublishingChatMessage,
    updates: AsyncThrowingStream<AIChatStreamUpdate, Error>
  ) {
    self.initialMessage = initialMessage
    self.updates = updates
  }
}
