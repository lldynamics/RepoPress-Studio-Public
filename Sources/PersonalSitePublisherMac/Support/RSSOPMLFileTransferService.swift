import AppKit
import PublishingCoreSupport
import PublishingKnowledgeCore
import UniformTypeIdentifiers

@MainActor
enum RSSOPMLFileTransferService {
  struct ImportResult {
    let feedIDs: [UUID]
  }

  struct ExportResult {
    let destinationURL: URL
    let exportedSubscriptionCount: Int
    let excludedSubscriptionCount: Int
  }

  static func importOPML(
    into store: RSSReaderStore,
    presentingWindow: NSWindow? = nil,
    selectImportURL: (@MainActor () async -> URL?)? = nil,
    confirmPrivacyAction:
      (@MainActor (RSSSubscriptionURLPrivacyReport) async -> RSSOPMLExportPrivacyAction?)? = nil
  ) async throws -> ImportResult? {
    let selectedURL: URL?
    if let selectImportURL {
      selectedURL = await selectImportURL()
    } else {
      selectedURL = await defaultSelectImportURL(presentingWindow: presentingWindow)
    }
    guard let url = selectedURL else {
      return nil
    }

    let originalData: Data
    do {
      originalData = try BoundedFileReader.data(at: url, maximumByteCount: 5 * 1024 * 1024)
    } catch BoundedFileReadError.exceedsByteLimit(_, _) {
      throw RSSReaderError.invalidOPML(String(localized: "文件超过 5 MB"))
    }
    let subscriptions = try RSSOPMLParser.parse(data: originalData)
    let riskReport = RSSOPMLWriter.scanExportRisks(subscriptions: subscriptions)
    let importData: Data

    if riskReport.hasSuspectedCredentialQueryParameters {
      let chosenAction: RSSOPMLExportPrivacyAction?
      if let confirmPrivacyAction {
        chosenAction = await confirmPrivacyAction(riskReport)
      } else {
        chosenAction = await defaultConfirmImportPrivacyAction(
          for: riskReport,
          presentingWindow: presentingWindow
        )
      }
      guard let action = chosenAction else {
        return nil
      }
      importData =
        try RSSOPMLWriter.prepareDocument(
          subscriptions: subscriptions,
          privacyAction: action
        ).data
    } else {
      importData = originalData
    }

    let importedSubscriptions = try RSSOPMLParser.parse(data: importData)
    for subscription in importedSubscriptions {
      if let siteURL = subscription.siteURL,
        RSSSubscriptionURLPrivacy.containsUserInfo(siteURL)
      {
        throw RSSReaderError.invalidOPML(String(localized: "站点地址不得包含 URL 用户名或密码。"))
      }
    }
    let feedIDs = try applyImportedSubscriptions(importedSubscriptions, into: store)
    return ImportResult(feedIDs: feedIDs)
  }

  static func applyImportedSubscriptions(
    _ importedSubscriptions: [RSSOPMLSubscription],
    into store: RSSReaderStore
  ) throws -> [UUID] {
    try importedSubscriptions.map { subscription in
      let feedID = try store.addFeed(
        url: subscription.url,
        title: subscription.title,
        siteURL: subscription.siteURL
      )
      if let folder = subscription.folder,
        let feed = store.feeds.first(where: { $0.id == feedID })
      {
        try store.updateFeedMetadata(
          feedID: feedID,
          customTitle: feed.customTitle,
          folder: folder,
          isPinned: feed.isPinned,
          isPaused: feed.isPaused,
          isMutedFromUnreadCounts: feed.isMutedFromUnreadCounts,
          isVIP: feed.isVIP,
          autoFullTextOverride: feed.autoFullTextOverride,
          autoTranslateOverride: feed.autoTranslateOverride,
          customRefreshIntervalMinutes: feed.customRefreshIntervalMinutes
        )
      }
      return feedID
    }
  }

  static func makeExportSubscriptions(from feeds: [RSSFeed]) -> [RSSOPMLSubscription] {
    feeds.map {
      RSSOPMLSubscription(
        title: $0.displayTitle,
        url: $0.url,
        siteURL: $0.siteURL,
        folder: $0.normalizedFolder
      )
    }
  }

  static func exportOPML(
    from store: RSSReaderStore,
    presentingWindow: NSWindow? = nil,
    confirmPrivacyAction:
      (@MainActor (RSSSubscriptionURLPrivacyReport) async -> RSSOPMLExportPrivacyAction?)? = nil,
    selectExportURL: (@MainActor () async -> URL?)? = nil
  ) async throws -> ExportResult? {
    guard !store.feeds.isEmpty else {
      throw RSSReaderError.invalidOPML(String(localized: "没有可导出的 RSS 订阅。"))
    }

    let subscriptions = makeExportSubscriptions(from: store.feeds)
    let riskReport = RSSOPMLWriter.scanExportRisks(subscriptions: subscriptions)
    guard !riskReport.hasBlockingUserInfo else {
      throw RSSReaderError.invalidOPML(
        String(localized: "订阅地址包含 URL 用户名或密码，请先修改地址。")
      )
    }

    let privacyAction: RSSOPMLExportPrivacyAction
    if riskReport.hasSuspectedCredentialQueryParameters {
      let chosenAction: RSSOPMLExportPrivacyAction?
      if let confirmPrivacyAction {
        chosenAction = await confirmPrivacyAction(riskReport)
      } else {
        chosenAction = await defaultConfirmExportPrivacyAction(
          for: riskReport,
          presentingWindow: presentingWindow
        )
      }
      guard let selectedAction = chosenAction else {
        return nil
      }
      privacyAction = selectedAction
    } else {
      privacyAction = .redactCredentialQueryValues
    }

    let prepared = try RSSOPMLWriter.prepareDocument(
      subscriptions: subscriptions,
      title: "RepoPress Studio RSS 订阅",
      privacyAction: privacyAction
    )
    let chosenExportURL: URL?
    if let selectExportURL {
      chosenExportURL = await selectExportURL()
    } else {
      chosenExportURL = await defaultSelectExportURL(presentingWindow: presentingWindow)
    }
    guard let selectedURL = chosenExportURL else {
      return nil
    }

    let destinationURL =
      selectedURL.pathExtension.isEmpty
      ? selectedURL.appendingPathExtension("opml")
      : selectedURL
    try prepared.data.write(to: destinationURL, options: .atomic)
    return ExportResult(
      destinationURL: destinationURL,
      exportedSubscriptionCount: prepared.exportedSubscriptionCount,
      excludedSubscriptionCount: prepared.excludedSubscriptionCount
    )
  }

  static func defaultSelectImportURL(presentingWindow: NSWindow? = nil) async -> URL? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [
      .xml,
      UTType(filenameExtension: "opml") ?? .data,
    ]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.canChooseFiles = true
    let response = await WindowSheetPresenter.response(to: panel, in: presentingWindow)
    return response == .OK ? panel.url : nil
  }

  static func defaultSelectExportURL(presentingWindow: NSWindow? = nil) async -> URL? {
    let panel = NSSavePanel()
    panel.title = String(localized: "导出 OPML")
    panel.message = String(localized: "OPML 仅包含订阅名称与地址，不包含文章缓存或阅读状态。")
    panel.prompt = String(localized: "导出")
    panel.allowedContentTypes = [UTType(filenameExtension: "opml") ?? .xml]
    panel.canCreateDirectories = true
    panel.isExtensionHidden = false
    panel.nameFieldStringValue = "rss-subscriptions.opml"
    let response = await WindowSheetPresenter.response(to: panel, in: presentingWindow)
    return response == .OK ? panel.url : nil
  }

  static func defaultConfirmImportPrivacyAction(
    for riskReport: RSSSubscriptionURLPrivacyReport,
    presentingWindow: NSWindow? = nil
  ) async -> RSSOPMLExportPrivacyAction? {
    await confirmPrivacyAction(
      title: String(localized: "OPML 中的地址可能包含访问凭证"),
      informativeText: credentialRiskDescription(
        report: riskReport,
        actionDescription: String(
          localized:
            "可以将疑似凭证值替换为 REDACTED 后导入，或排除有风险的订阅。脱敏后需要有效凭证的订阅可能无法刷新。"
        )
      ),
      redactButtonTitle: String(localized: "脱敏后导入"),
      excludeButtonTitle: String(localized: "排除后导入"),
      presentingWindow: presentingWindow
    )
  }

  static func defaultConfirmExportPrivacyAction(
    for riskReport: RSSSubscriptionURLPrivacyReport,
    presentingWindow: NSWindow? = nil
  ) async -> RSSOPMLExportPrivacyAction? {
    await confirmPrivacyAction(
      title: String(localized: "导出前处理可能的访问凭证"),
      informativeText: credentialRiskDescription(
        report: riskReport,
        actionDescription: String(
          localized: "可以保留订阅并将疑似凭证值替换为 REDACTED，或整个排除这些订阅。"
        )
      ),
      redactButtonTitle: String(localized: "脱敏导出"),
      excludeButtonTitle: String(localized: "排除风险订阅"),
      presentingWindow: presentingWindow
    )
  }

  private static func confirmPrivacyAction(
    title: String,
    informativeText: String,
    redactButtonTitle: String,
    excludeButtonTitle: String,
    presentingWindow: NSWindow? = nil
  ) async -> RSSOPMLExportPrivacyAction? {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = informativeText
    alert.addButton(withTitle: redactButtonTitle)
    alert.addButton(withTitle: excludeButtonTitle)
    alert.addButton(withTitle: String(localized: "取消"))
    switch await WindowSheetPresenter.response(to: alert, in: presentingWindow) {
    case .alertFirstButtonReturn:
      return .redactCredentialQueryValues
    case .alertSecondButtonReturn:
      return .excludeSubscriptionsWithCredentialQuery
    default:
      return nil
    }
  }

  static func credentialRiskDescription(
    report: RSSSubscriptionURLPrivacyReport,
    actionDescription: String
  ) -> String {
    let names = report.suspectedCredentialQueryParameterNames
      .prefix(8)
      .joined(separator: "、")
    let parameterSummary =
      names.isEmpty
      ? String(localized: "未识别具体参数名。")
      : String(localized: "疑似参数：\(names)。")
    return String(
      localized:
        "检测到 \(report.affectedSubscriptionCount) 个订阅可能包含访问凭证。\(parameterSummary)\n\n\(actionDescription)"
    )
  }
}
