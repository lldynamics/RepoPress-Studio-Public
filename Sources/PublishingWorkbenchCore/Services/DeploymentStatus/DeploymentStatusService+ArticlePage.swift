import Foundation

extension DeploymentStatusService {
  func articlePageSignals(
    siteURLText: String?,
    profile: SiteProfile,
    releaseRecord: ReleaseRecord?,
    allowsLegacyBodyEvidence: Bool = false
  ) async -> [DeploymentStatusSignal] {
    guard let releaseRecord else { return [] }
    let resolvedURL: String?
    if let frozenURL = releaseRecord.publicURLText {
      resolvedURL = frozenURL
    } else if let siteURLText, let base = URL(string: siteURLText),
      let path = releaseRecord.publicPath
    {
      let relative = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      resolvedURL =
        relative.isEmpty
        ? base.absoluteString
        : base.appendingPathComponent(relative, isDirectory: path.hasSuffix("/")).absoluteString
    } else if let siteURLText, let markdownPath = releaseRecord.markdownPath {
      resolvedURL = articleURL(
        siteURLText: siteURLText, markdownPath: markdownPath, siteKind: profile.siteKind)
    } else {
      resolvedURL = nil
    }
    guard let articleURLText = resolvedURL, let articleURL = URL(string: articleURLText),
      ["http", "https"].contains(articleURL.scheme?.lowercased() ?? ""), articleURL.host != nil
    else {
      return [
        DeploymentStatusSignal(
          level: .unknown, title: CoreL10n.text("发布页面内容"),
          message: CoreL10n.text("缺少文章公开地址，无法验证本次发布。"))
      ]
    }

    var request = URLRequest(url: articleURL)
    request.httpMethod = "GET"
    request.setValue(
      "PersonalSitePublisherMac/DeploymentArticleCheck", forHTTPHeaderField: "User-Agent")

    do {
      let (data, response) = try await transport.data(for: request)
      try BoundedHTTPResponseLoader.validate(
        data,
        response: response,
        maximumByteCount: URLSessionRemoteRepositoryHTTPTransport.maximumResponseByteCount
      )
      guard let httpResponse = response as? HTTPURLResponse else {
        return [
          DeploymentStatusSignal(
            level: .unknown,
            title: CoreL10n.text("发布页面内容"),
            message: CoreL10n.text("文章页面没有返回 HTTP 状态。"),
            urlText: articleURLText
          )
        ]
      }
      guard (200..<400).contains(httpResponse.statusCode) else {
        return [
          DeploymentStatusSignal(
            level: .failed,
            title: CoreL10n.text("发布页面内容"),
            message: CoreL10n.format("文章页面 HTTP %@。", String(httpResponse.statusCode)),
            urlText: articleURLText
          )
        ]
      }

      let body =
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
      var versionSignal = articleSourceVersionSignal(
        body: body, expectedDigest: releaseRecord.sourceDocumentDigest, urlText: articleURLText)
      if allowsLegacyBodyEvidence, versionSignal.diagnostic == .missingMarker,
        let evidence = await legacyBodySignal(
          html: body, profile: profile, record: releaseRecord, urlText: articleURLText)
      {
        versionSignal = evidence
      }
      let seoSignal = articlePageSEOSignal(body: body, expectedURLText: articleURLText)
      let socialSignal = articlePageSocialSignal(
        body: body,
        expectedTitle: releaseRecord.draftTitle,
        expectedSummary: releaseRecord.draftSummary,
        expectedImageAltText: releaseRecord.draftCoverAltText,
        expectedURLText: articleURLText
      )
      guard let expectedTitle = releaseRecord.draftTitle?.trimmedForPublishing.nilIfEmpty else {
        return [
          DeploymentStatusSignal(
            level: .success,
            title: CoreL10n.text("发布页面内容"),
            message: CoreL10n.text("文章页面可访问。"),
            urlText: articleURLText
          ),
          seoSignal,
        ] + [versionSignal] + [socialSignal].compactMap { $0 }
      }

      if HTMLMetadataScanner.decodeEntities(body).localizedCaseInsensitiveContains(expectedTitle) {
        return [
          DeploymentStatusSignal(
            level: .success,
            title: CoreL10n.text("发布页面内容"),
            message: CoreL10n.format("已在发布页面找到文章标题：%@", expectedTitle),
            urlText: articleURLText
          ),
          seoSignal,
        ] + [versionSignal] + [socialSignal].compactMap { $0 }
      }
      return [
        DeploymentStatusSignal(
          level: .failed,
          title: CoreL10n.text("发布页面内容"),
          message: CoreL10n.format("文章页面可访问，但没有找到文章标题：%@", expectedTitle),
          urlText: articleURLText
        ),
        seoSignal,
      ] + [versionSignal] + [socialSignal].compactMap { $0 }
    } catch {
      return [
        DeploymentStatusSignal(
          level: .failed,
          title: CoreL10n.text("发布页面内容"),
          message: CoreL10n.format("读取文章页面失败：%@", error.localizedDescription),
          urlText: articleURLText
        )
      ]
    }
  }

}
