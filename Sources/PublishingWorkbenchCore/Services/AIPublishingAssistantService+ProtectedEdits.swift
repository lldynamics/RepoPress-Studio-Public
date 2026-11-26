extension AIPublishingAssistantService {
  /// Applies only the protected edit post-processors used by the article
  /// editor. Marker-based automation plans are intentionally left to the
  /// native tool-calling agent path and are never parsed on ordinary replies.
  func preparingProtectedEdit(
    in message: AIPublishingChatMessage,
    request: AIPublishingChatRequest
  ) -> AIPublishingChatMessage {
    guard request.contextMode == .site else { return message }
    if let reformatReply = AIPublishingChatReformatService.prepareReply(
      message,
      request: request
    ) {
      return reformatReply
    }
    if let structuredEditReply = AIPublishingChatStructuredEditService.prepareReply(
      message,
      request: request
    ) {
      return structuredEditReply
    }
    if let translationDraftReply = AIPublishingChatTranslationDraftService.prepareReply(
      message,
      request: request
    ) {
      return translationDraftReply
    }
    if let directEditReply = AIPublishingChatDirectEditService.prepareReply(
      message,
      request: request
    ) {
      return directEditReply
    }
    return message
  }
}
