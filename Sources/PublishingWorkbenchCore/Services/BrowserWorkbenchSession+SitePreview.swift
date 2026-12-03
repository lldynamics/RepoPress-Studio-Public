import Foundation
import PublishingDomainContracts
import PublishingPreviewCore

extension BrowserWorkbenchSession {
  func captureSitePreview(
    _ payload: [String: Any], store: WorkbenchStore
  ) async throws -> [String: Any] {
    try requireWritable(store)
    guard let renderSite else { throw BrowserWorkbenchFailure(status: 503, message: "站点实景不可用。") }
    guard !capturing else { throw BrowserWorkbenchFailure(status: 409, message: "正在生成站点实景，请稍后重试。") }
    capturing = true
    defer { capturing = false }
    let article = try matchingDraft(payload, store: store)
    let id = article.id
    let title = article.title
    let preparation: LocalSiteExternalPreviewPreparation
    do { preparation = try await store.prepareLocalSiteExternalPreview(for: id) } catch {
      throw BrowserWorkbenchFailure(status: 409, message: "请先把文章保存到当前站点项目，并在 Mac 检查站点预览。")
    }
    let url = preparation.articleURL
    guard LocalSitePreviewPageReadinessService.isAllowedLoopbackURL(url),
      let plan = store.localSitePreviewPlan,
      let fingerprint = plan.executionIdentity?.fingerprint
    else {
      throw BrowserWorkbenchFailure(status: 409, message: "当前站点没有可用的本机预览。")
    }
    if !store.localSitePreviewRuntimeStatus.isRunning {
      let preview = WorkbenchLocalSitePreviewFeatureFacade(store: store)
      var disposition = preview.start()
      if case .needsConfirmation(let request) = disposition {
        let profile = store.activeProfile
        guard !showingBuildRequest, request.profileID == profile.id else {
          throw BrowserWorkbenchFailure(status: 409, message: "请在 Mac 的本地预览中确认并启动站点命令，再重试。")
        }
        showingBuildRequest = true
        defer { showingBuildRequest = false }
        let approved = await requestBuildPermission(
          profile.name, request.repositoryPath, [request.command])
        try Task.checkCancellation()
        try requireWritable(store)
        try requireActiveSite(store)
        _ = try matchingDraft(payload, store: store)
        guard approved, store.activeProfile == profile else {
          throw BrowserWorkbenchFailure(status: 403, message: "请在 Mac 的本地预览中确认并启动站点命令，再重试。")
        }
        disposition = preview.authorizeAndStart(request)
      }
      guard case .started = disposition else {
        throw BrowserWorkbenchFailure(status: 409, message: "请在 Mac 的本地预览中确认并启动站点命令，再重试。")
      }
    }
    let generation = store.localSitePreviewValidationGeneration
    let ready = await LocalSitePreviewPageReadinessService().waitUntilReady(
      url, maxAttempts: LocalSitePreviewStartupBudget.maximumReadinessAttempts(for: plan.siteKind),
      maximumWait: LocalSitePreviewStartupBudget.maximumReadinessWait(for: plan.siteKind))
    func checkPreview() async throws {
      try Task.checkCancellation()
      guard
        await store.isLocalSiteExternalPreviewCurrent(
          preparation, targetURL: url, executionFingerprint: fingerprint,
          previewGeneration: generation)
      else { throw BrowserWorkbenchFailure(status: 409, message: "文章或预览已变化，请重新生成。") }
    }
    guard ready else { throw BrowserWorkbenchFailure(status: 503, message: "文章的站点预览还未就绪。") }
    try await checkPreview()
    let pixels = try await renderSite(url)
    try await checkPreview()
    _ = try matchingDraft(payload, store: store)
    var result = ["title": title, "image": pixels.base64EncodedString(), "mimeType": "image/jpeg"]
    if allowLocalPreviewLink() { result["interactiveURL"] = url.absoluteString }
    return result
  }

}
