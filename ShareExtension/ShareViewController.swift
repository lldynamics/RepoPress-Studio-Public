import AppKit
import Foundation
import UniformTypeIdentifiers
import os

final class ShareViewController: NSViewController {
  private let titleLabel = NSTextField(labelWithString: ShareL10n.text("速存到 RepoPress"))
  private let detailLabel = NSTextField(
    wrappingLabelWithString: ShareL10n.text("正在读取共享内容…")
  )
  private let warningLabel = NSTextField(wrappingLabelWithString: "")
  private let progressIndicator = NSProgressIndicator()

  private let formStack = NSStackView()
  private let itemTitleField = NSTextField(string: "")
  private let folderPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
  private let tagsField = NSTextField(string: "")
  private let annotationField = NSTextField(string: "")

  private let cancelButton = NSButton(title: ShareL10n.text("取消"), target: nil, action: nil)
  private let saveButton = NSButton(
    title: ShareL10n.text("保存到 RepoPress"), target: nil, action: nil)
  private let doneButton = NSButton(title: ShareL10n.text("完成"), target: nil, action: nil)

  private var activeTask: Task<Void, Never>?
  private var loadedPayloads: [IntakePayload] = []
  private var folderChoices: [IntakeFolderChoice] = []
  private var loadWarnings: [String] = []
  private var hasCompletedRequest = false
  private var savedCount = 0

  override func loadView() {
    let view = NSView()
    view.translatesAutoresizingMaskIntoConstraints = false

    titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
    detailLabel.textColor = .secondaryLabelColor
    detailLabel.maximumNumberOfLines = 3
    detailLabel.lineBreakMode = .byTruncatingMiddle

    warningLabel.textColor = .systemOrange
    warningLabel.font = .systemFont(ofSize: 12)
    warningLabel.maximumNumberOfLines = 0
    warningLabel.isHidden = true

    progressIndicator.style = .spinning
    progressIndicator.controlSize = .small
    progressIndicator.startAnimation(nil)

    configureFormControls()

    cancelButton.target = self
    cancelButton.action = #selector(cancelStaging)
    cancelButton.keyEquivalent = "\u{1b}"
    cancelButton.setAccessibilityIdentifier("share-quick-save-cancel")

    saveButton.target = self
    saveButton.action = #selector(confirmSave)
    saveButton.keyEquivalent = "\r"
    saveButton.bezelStyle = .rounded
    saveButton.isHidden = true
    saveButton.setAccessibilityIdentifier("share-quick-save-submit")

    doneButton.target = self
    doneButton.action = #selector(finish)
    doneButton.isHidden = true
    doneButton.setAccessibilityIdentifier("share-quick-save-done")

    let headerRow = NSStackView(views: [titleLabel, NSView(), progressIndicator])
    headerRow.orientation = .horizontal
    headerRow.alignment = .centerY
    headerRow.spacing = 8

    let buttonSpacer = NSView()
    buttonSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let buttonRow = NSStackView(views: [buttonSpacer, cancelButton, saveButton, doneButton])
    buttonRow.orientation = .horizontal
    buttonRow.spacing = 8

    let rootStack = NSStackView(views: [
      headerRow,
      detailLabel,
      warningLabel,
      formStack,
      buttonRow,
    ])
    rootStack.orientation = .vertical
    rootStack.alignment = .leading
    rootStack.spacing = 12
    rootStack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(rootStack)

    NSLayoutConstraint.activate([
      headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
      formStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
      buttonRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
      rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
      rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
      rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 20),
      rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20),
      view.widthAnchor.constraint(greaterThanOrEqualToConstant: 420),
    ])

    self.view = view
  }

  private func configureFormControls() {
    itemTitleField.placeholderString = ShareL10n.text("自定义标题（留空使用默认标题）")
    itemTitleField.setAccessibilityLabel(ShareL10n.text("资料标题"))
    itemTitleField.setAccessibilityIdentifier("share-quick-save-title")

    folderPopUp.setAccessibilityLabel(ShareL10n.text("资料库目录"))
    folderPopUp.setAccessibilityIdentifier("share-quick-save-folder")
    reloadFolderChoices()

    tagsField.placeholderString = ShareL10n.text("多个标签用逗号分隔（可选）")
    tagsField.setAccessibilityLabel(ShareL10n.text("资料标签"))
    tagsField.setAccessibilityIdentifier("share-quick-save-tags")

    annotationField.placeholderString = ShareL10n.text("补充一句批注或想法（可选）")
    annotationField.usesSingleLineMode = false
    annotationField.cell?.wraps = true
    annotationField.cell?.isScrollable = false
    annotationField.lineBreakMode = .byWordWrapping
    annotationField.setAccessibilityLabel(ShareL10n.text("补充批注"))
    annotationField.setAccessibilityIdentifier("share-quick-save-annotation")
    annotationField.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true

    formStack.orientation = .vertical
    formStack.alignment = .leading
    formStack.spacing = 10
    formStack.isHidden = true

    let rows: [(String, NSView)] = [
      (ShareL10n.text("标题"), itemTitleField),
      (ShareL10n.text("目录"), folderPopUp),
      (ShareL10n.text("标签"), tagsField),
      (ShareL10n.text("批注"), annotationField),
    ]
    for (labelText, control) in rows {
      let label = NSTextField(labelWithString: labelText)
      label.font = .systemFont(ofSize: 12, weight: .medium)
      label.textColor = .secondaryLabelColor
      label.alignment = .right
      label.translatesAutoresizingMaskIntoConstraints = false
      label.widthAnchor.constraint(equalToConstant: 52).isActive = true

      control.translatesAutoresizingMaskIntoConstraints = false
      let row = NSStackView(views: [label, control])
      row.orientation = .horizontal
      row.alignment = labelText == ShareL10n.text("批注") ? .top : .centerY
      row.spacing = 10
      formStack.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: formStack.widthAnchor).isActive = true
    }
  }

  private func reloadFolderChoices() {
    folderPopUp.removeAllItems()
    var choices: [IntakeFolderChoice] = [.preserveExisting, .unfiled]
    folderPopUp.addItem(withTitle: ShareL10n.text("自动归档（默认位置）"))
    folderPopUp.addItem(withTitle: ShareL10n.text("未归档资料"))

    let syncedFolders = IntakeStagingStore.loadSyncedLibraryFolders()
    if !syncedFolders.isEmpty {
      folderPopUp.menu?.addItem(.separator())
      for folder in syncedFolders {
        folderPopUp.addItem(withTitle: folder.name)
        choices.append(.folder(id: folder.id, name: folder.name))
      }
    }
    folderChoices = choices
    folderPopUp.selectItem(at: 0)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    activeTask = Task { @MainActor [weak self] in
      await self?.prepareSharedItemsForEditing()
    }
  }

  @MainActor
  private func prepareSharedItemsForEditing() async {
    Self.sweepStaleTemporaryShares()
    let extensionItems = extensionContext?.inputItems as? [NSExtensionItem] ?? []
    let providers = extensionItems.flatMap { $0.attachments ?? [] }

    guard !providers.isEmpty else {
      showFailure(ShareL10n.text("没有收到可保存的内容。"))
      return
    }

    var loaded: [IntakePayload] = []
    defer { cleanupUnstagedFiles(in: loaded) }
    var warnings: [String] = []
    for (index, provider) in providers.enumerated() {
      if Task.isCancelled || hasCompletedRequest { return }
      detailLabel.stringValue = ShareL10n.format(
        "正在读取第 %1$lld 项，共 %2$lld 项…",
        index + 1,
        providers.count
      )
      do {
        let payload = try await IntakeLoader.load(from: provider)
        loaded.append(payload)
        try Task.checkCancellation()
      } catch is CancellationError {
        return
      } catch {
        warnings.append(error.localizedDescription)
      }
    }

    guard !Task.isCancelled, !hasCompletedRequest else { return }
    guard let primary = loaded.first else {
      showFailure(warnings.first ?? ShareL10n.text("没有收到可保存的内容。"))
      return
    }

    loadedPayloads = loaded
    loaded.removeAll()
    loadWarnings = warnings
    progressIndicator.stopAnimation(nil)
    progressIndicator.isHidden = true

    itemTitleField.stringValue = primary.suggestedTitle
    detailLabel.stringValue =
      loadedPayloads.count == 1
      ? primary.previewSummary
      : ShareL10n.format("共 %1$lld 项内容 · 首项：%2$@", loadedPayloads.count, primary.previewSummary)
    let onlySubscriptions = loadedPayloads.allSatisfy(\.isSubscription)
    tagsField.isEnabled = !onlySubscriptions
    annotationField.isEnabled = !onlySubscriptions
    folderPopUp.item(at: 1)?.isEnabled = !onlySubscriptions
    var visibleWarnings: [String] = []
    if loadedPayloads.contains(where: \.isSubscription) {
      visibleWarnings.append(
        ShareL10n.text("订阅仅支持标题和目录；标签、批注及未归档选项只应用于其他资料。")
      )
    }
    if let firstWarning = warnings.first {
      visibleWarnings.append(ShareL10n.format("已跳过无法读取的附件：%@", firstWarning))
    }
    warningLabel.stringValue = visibleWarnings.joined(separator: "\n")
    warningLabel.isHidden = visibleWarnings.isEmpty
    formStack.isHidden = false
    saveButton.isHidden = false
    view.window?.makeFirstResponder(itemTitleField)
  }

  @objc
  private func confirmSave() {
    guard !hasCompletedRequest, !loadedPayloads.isEmpty else { return }
    let edits = currentUserEdits()
    setFormEnabled(false)
    progressIndicator.isHidden = false
    progressIndicator.startAnimation(nil)

    let payloadsToStage = loadedPayloads
    loadedPayloads = []
    activeTask = Task { @MainActor in
      await stageEditedPayloads(payloadsToStage, edits: edits)
    }
  }

  private func currentUserEdits() -> IntakeUserEdits {
    let customTitle = itemTitleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let parsedTags =
      tagsField.stringValue
      .split { $0 == "," || $0 == "，" || $0 == "、" }
      .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64)) }
      .filter { !$0.isEmpty }
    let noteText = annotationField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let selectedMenuIndex = folderPopUp.indexOfSelectedItem
    let folderChoice = resolveSelectedFolderChoice(menuIndex: selectedMenuIndex)
    return IntakeUserEdits(
      customTitle: customTitle.isEmpty ? nil : String(customTitle.prefix(200)),
      tags: Array(parsedTags.prefix(24)),
      folderChoice: folderChoice,
      annotation: noteText.isEmpty ? nil : String(noteText.prefix(10_000))
    )
  }

  private func resolveSelectedFolderChoice(menuIndex: Int) -> IntakeFolderChoice {
    guard menuIndex >= 0 else { return .preserveExisting }
    if menuIndex == 0 { return .preserveExisting }
    if menuIndex == 1 { return .unfiled }
    // Menu item at index 2 is a separator when synced folders exist.
    let choiceIndex = menuIndex - 1
    guard folderChoices.indices.contains(choiceIndex) else { return .preserveExisting }
    return folderChoices[choiceIndex]
  }

  private func setFormEnabled(_ isEnabled: Bool) {
    itemTitleField.isEnabled = isEnabled
    folderPopUp.isEnabled = isEnabled
    tagsField.isEnabled = isEnabled
    annotationField.isEnabled = isEnabled
    saveButton.isEnabled = isEnabled
  }

  @MainActor
  private func stageEditedPayloads(
    _ payloads: [IntakePayload],
    edits: IntakeUserEdits
  ) async {
    defer { cleanupUnstagedFiles(in: payloads) }
    var failures: [String] = loadWarnings
    for (index, payload) in payloads.enumerated() {
      if Task.isCancelled || hasCompletedRequest {
        return
      }
      detailLabel.stringValue = ShareL10n.format(
        "正在保存第 %1$lld 项，共 %2$lld 项…",
        index + 1,
        payloads.count
      )
      let itemEdits = index == 0 ? edits : edits.clearingPrimaryTitle()
      do {
        try await IntakeStagingStore.stage(payload, edits: itemEdits)
        savedCount += 1
      } catch is CancellationError {
        return
      } catch {
        failures.append(error.localizedDescription)
      }
    }

    guard !Task.isCancelled, !hasCompletedRequest else { return }
    formStack.isHidden = true
    warningLabel.isHidden = true
    saveButton.isHidden = true
    if let firstFailure = failures.first {
      showFailure(firstFailure)
    } else {
      showSuccess(savedCount)
    }
  }

  @MainActor
  private func showSuccess(_ count: Int) {
    titleLabel.stringValue = ShareL10n.text("已交给 RepoPress，等待导入")
    detailLabel.stringValue =
      count == 1
      ? ShareL10n.text("资料已放入待导入收件箱。打开 RepoPress 后会完成导入。")
      : ShareL10n.format("%lld 项资料已放入待导入收件箱。打开 RepoPress 后会完成导入。", count)
    progressIndicator.stopAnimation(nil)
    progressIndicator.isHidden = true
    cancelButton.isHidden = true

    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      self?.finish()
    }
  }

  @MainActor
  private func showFailure(_ message: String) {
    titleLabel.stringValue =
      savedCount > 0 ? ShareL10n.text("部分资料已加入收件箱") : ShareL10n.text("无法保存到 RepoPress")
    detailLabel.stringValue =
      savedCount > 0
      ? ShareL10n.format("已暂存 %1$lld 项；其余内容未暂存：%2$@", savedCount, message)
      : message
    formStack.isHidden = true
    warningLabel.isHidden = true
    saveButton.isHidden = true
    progressIndicator.stopAnimation(nil)
    progressIndicator.isHidden = true
    cancelButton.isHidden = true
    doneButton.isHidden = false
  }

  private static func sweepStaleTemporaryShares() {
    let fileManager = FileManager.default
    let cutoff = Date().addingTimeInterval(-3_600)
    let tempItems: [URL]
    do {
      tempItems = try fileManager.contentsOfDirectory(
        at: fileManager.temporaryDirectory,
        includingPropertiesForKeys: [.contentModificationDateKey],
        options: []
      )
    } catch {
      return
    }
    for url in tempItems where url.lastPathComponent.hasPrefix("RepoPressShare-") {
      do {
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
        if let modifiedAt = values.contentModificationDate, modifiedAt < cutoff {
          try fileManager.removeItem(at: url)
        }
      } catch {
        continue
      }
    }
  }

  private func cleanupUnstagedFiles(in payloads: [IntakePayload]) {
    for payload in payloads {
      if case .file(let sourceURL, _, _) = payload {
        do {
          try FileManager.default.removeItem(at: sourceURL)
        } catch {
          // Best-effort temporary cleanup.
        }
      }
    }
  }

  @objc
  private func cancelStaging() {
    guard !hasCompletedRequest else { return }
    hasCompletedRequest = true
    activeTask?.cancel()
    activeTask = nil
    cleanupUnstagedFiles(in: loadedPayloads)
    loadedPayloads = []
    extensionContext?.cancelRequest(
      withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
    )
  }

  @objc
  private func finish() {
    guard !hasCompletedRequest else { return }
    hasCompletedRequest = true
    activeTask = nil
    extensionContext?.completeRequest(returningItems: nil)
  }
}

private enum IntakeFolderChoice: Sendable {
  case preserveExisting
  case unfiled
  case folder(id: String, name: String)
}

private struct IntakeUserEdits: Sendable {
  var customTitle: String?
  var tags: [String]
  var folderChoice: IntakeFolderChoice
  var annotation: String?

  func clearingPrimaryTitle() -> IntakeUserEdits {
    var copy = self
    copy.customTitle = nil
    return copy
  }

  func supportedEdits(for payload: IntakePayload) -> IntakeUserEdits {
    guard payload.isSubscription else { return self }
    var copy = self
    copy.tags = []
    copy.annotation = nil
    if case .unfiled = copy.folderChoice { copy.folderChoice = .preserveExisting }
    return copy
  }
}

private struct SyncedLibraryFolderEntry: Decodable, Sendable {
  let id: UUID
  let name: String
}

@MainActor
private enum IntakeLoader {
  static func load(from provider: NSItemProvider) async throws -> IntakePayload {
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      let url = try await loadOwnedFileURL(
        from: provider,
        typeIdentifier: UTType.fileURL.identifier
      )
      return try filePayload(from: url, suggestedName: provider.suggestedName, contentType: nil)
    }

    if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
      let url = try await loadURL(from: provider, typeIdentifier: UTType.url.identifier)
      if let subscription = rssSubscriptionPayloadIfMatched(
        from: url,
        suggestedName: provider.suggestedName
      ) {
        return subscription
      }
      guard url.scheme?.lowercased() == "https",
        url.host != nil,
        url.user == nil,
        url.password == nil,
        url.absoluteString.lengthOfBytes(using: .utf8) <= 16_384
      else {
        throw IntakeError.unsupportedURL
      }
      return .webURL(url: url, title: provider.suggestedName)
    }

    if let contentType = supportedFileContentType(in: provider) {
      let url = try await loadOwnedFileRepresentation(
        from: provider,
        typeIdentifier: contentType.identifier
      )
      return try filePayload(
        from: url,
        suggestedName: provider.suggestedName,
        contentType: contentType
      )
    }

    if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
      let text = try await loadText(from: provider)
      let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedText.isEmpty else { throw IntakeError.emptyText }
      guard text.lengthOfBytes(using: .utf8) <= IntakeStagingStore.maximumNoteBytes else {
        throw IntakeError.noteTooLarge
      }
      if let url = URL(string: trimmedText) {
        if let subscription = rssSubscriptionPayloadIfMatched(
          from: url,
          suggestedName: provider.suggestedName
        ) {
          return subscription
        }
        if url.scheme?.lowercased() == "https",
          url.host != nil,
          url.user == nil,
          url.password == nil,
          url.absoluteString.lengthOfBytes(using: .utf8) <= 16_384
        {
          return .webURL(url: url, title: provider.suggestedName)
        }
      }
      return .note(text: text, title: provider.suggestedName)
    }

    throw IntakeError.unsupportedItem
  }

  private static func rssSubscriptionPayloadIfMatched(
    from url: URL,
    suggestedName: String?
  ) -> IntakePayload? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased()
    else { return nil }
    if scheme == "feed" {
      if components.host == nil,
        let nested = URL(string: components.path),
        let nestedScheme = nested.scheme?.lowercased(),
        nestedScheme == "http" || nestedScheme == "https",
        isSafeFeedSubscriptionURL(nested)
      {
        return .rssSubscription(url: nested, title: suggestedName)
      }
      guard components.user == nil, components.password == nil, components.fragment == nil,
        let host = components.host, !host.isEmpty
      else { return nil }
      var rewritten = components
      rewritten.scheme = "https"
      guard let candidate = rewritten.url, isSafeFeedSubscriptionURL(candidate) else { return nil }
      return .rssSubscription(url: candidate, title: suggestedName)
    }
    guard scheme == "http" || scheme == "https",
      isSafeFeedSubscriptionURL(url),
      isLikelyRSSFeedURL(url)
    else { return nil }
    return .rssSubscription(url: url, title: suggestedName)
  }

  private static func isSafeFeedSubscriptionURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      let host = url.host, !host.isEmpty,
      url.user == nil,
      url.password == nil,
      url.absoluteString.lengthOfBytes(using: .utf8) <= 16_384
    else { return false }
    return true
  }

  private static func isLikelyRSSFeedURL(_ url: URL) -> Bool {
    let ext = url.pathExtension.lowercased()
    if ext == "rss" || ext == "atom" { return true }
    let last = url.lastPathComponent.lowercased()
    if ["feed", "feed.xml", "rss", "rss.xml", "atom", "atom.xml", "index.xml", "feed.json"]
      .contains(last)
    {
      return true
    }
    let pathParts = url.pathComponents.map { $0.lowercased() }
    if pathParts.contains("feed") || pathParts.contains("rss") || pathParts.contains("atom") {
      return true
    }
    if let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems {
      let feedQueryValues: Set<String> = ["rss", "rss2", "atom", "json", "xml"]
      for item in queryItems {
        let name = item.name.lowercased()
        if name == "format" || name == "feed",
          let value = item.value?.lowercased(),
          feedQueryValues.contains(value)
        {
          return true
        }
      }
    }
    return false
  }

  private static func supportedFileContentType(in provider: NSItemProvider) -> UTType? {
    provider.registeredTypeIdentifiers
      .compactMap { UTType($0) }
      .first(where: { type in
        type.conforms(to: .pdf)
          || type.conforms(to: .image)
          || type.conforms(to: .html)
          || type.identifier == "net.daringfireball.markdown"
      })
  }

  private static func loadURL(
    from provider: NSItemProvider,
    typeIdentifier: String
  ) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, error in
        if let error {
          continuation.resume(throwing: error)
          return
        }
        if let url = item as? URL {
          continuation.resume(returning: url)
          return
        }
        if let url = item as? NSURL {
          continuation.resume(returning: url as URL)
          return
        }
        if let rawURL = item as? String,
          let url = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines))
        {
          continuation.resume(returning: url)
          return
        }
        continuation.resume(throwing: IntakeError.unreadableItem)
      }
    }
  }

  private static func loadText(from provider: NSItemProvider) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) {
        item, error in
        if let error {
          continuation.resume(throwing: error)
          return
        }
        if let text = item as? String {
          continuation.resume(returning: text)
          return
        }
        if let text = item as? NSString {
          continuation.resume(returning: text as String)
          return
        }
        continuation.resume(throwing: IntakeError.unreadableItem)
      }
    }
  }

  private static func loadOwnedFileURL(
    from provider: NSItemProvider,
    typeIdentifier: String
  ) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, error in
        if let error {
          continuation.resume(throwing: error)
          return
        }
        let sourceURL = (item as? URL) ?? (item as? NSURL).map { $0 as URL }
        guard let sourceURL else {
          continuation.resume(throwing: IntakeError.unreadableItem)
          return
        }
        do {
          continuation.resume(returning: try makeOwnedTemporaryCopy(of: sourceURL))
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  private static func loadOwnedFileRepresentation(
    from provider: NSItemProvider,
    typeIdentifier: String
  ) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
        if let error {
          continuation.resume(throwing: error)
          return
        }
        guard let url else {
          continuation.resume(throwing: IntakeError.unreadableItem)
          return
        }
        do {
          continuation.resume(returning: try makeOwnedTemporaryCopy(of: url))
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  nonisolated private static func makeOwnedTemporaryCopy(of sourceURL: URL) throws -> URL {
    let fileManager = FileManager.default
    let needsSecurityScope = sourceURL.startAccessingSecurityScopedResource()
    defer {
      if needsSecurityScope {
        sourceURL.stopAccessingSecurityScopedResource()
      }
    }

    let values = try sourceURL.resourceValues(
      forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
    )
    guard values.isRegularFile == true, values.isSymbolicLink != true else {
      throw IntakeError.unsupportedItem
    }
    guard (values.fileSize ?? 0) <= IntakeStagingStore.maximumFileBytes else {
      throw IntakeError.fileTooLarge
    }
    let temporaryName = "RepoPressShare-\(UUID().uuidString)"
    var destinationURL = fileManager.temporaryDirectory.appendingPathComponent(temporaryName)
    if !sourceURL.pathExtension.isEmpty {
      destinationURL.appendPathExtension(sourceURL.pathExtension)
    }
    try fileManager.copyItem(at: sourceURL, to: destinationURL)
    return destinationURL
  }

  private static func filePayload(
    from url: URL,
    suggestedName: String?,
    contentType: UTType?
  ) throws -> IntakePayload {
    var transferredOwnership = false
    defer {
      if !transferredOwnership {
        do {
          try FileManager.default.removeItem(at: url)
        } catch {
          // Best-effort temporary cleanup.
        }
      }
    }
    let needsSecurityScope = url.startAccessingSecurityScopedResource()
    defer {
      if needsSecurityScope {
        url.stopAccessingSecurityScopedResource()
      }
    }

    let values = try url.resourceValues(
      forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentTypeKey]
    )
    guard values.isRegularFile == true, values.isSymbolicLink != true else {
      throw IntakeError.unsupportedItem
    }
    let resolvedContentType = contentType ?? values.contentType
    guard isSupportedFile(url: url, contentType: resolvedContentType) else {
      throw IntakeError.unsupportedFile
    }
    guard (values.fileSize ?? 0) <= IntakeStagingStore.maximumFileBytes else {
      throw IntakeError.fileTooLarge
    }
    if resolvedContentType?.conforms(to: .image) == true,
      (values.fileSize ?? 0) > IntakeStagingStore.maximumImageBytes
    {
      throw IntakeError.imageTooLarge
    }

    guard let fileExtension = normalizedExtension(for: url, contentType: resolvedContentType) else {
      throw IntakeError.unsupportedFile
    }
    let displayName = sanitizedDisplayName(
      suggestedName ?? url.lastPathComponent,
      fileExtension: fileExtension
    )
    transferredOwnership = true
    return .file(
      sourceURL: url,
      originalFileName: displayName,
      storedFileName: "payload.\(fileExtension)"
    )
  }

  private static func isSupportedFile(url: URL, contentType: UTType?) -> Bool {
    guard let fileExtension = normalizedExtension(for: url, contentType: contentType) else {
      return false
    }
    let supportedDocumentExtensions: Set<String> = [
      "pdf", "md", "markdown", "mdx", "txt", "text", "html", "htm",
    ]
    if supportedDocumentExtensions.contains(fileExtension) { return true }

    let supportedImageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp"]
    return contentType?.conforms(to: .image) == true
      && supportedImageExtensions.contains(fileExtension)
  }

  private static func normalizedExtension(for url: URL, contentType: UTType?) -> String? {
    let pathExtension = url.pathExtension.lowercased()
    if !pathExtension.isEmpty { return pathExtension }
    if let preferredExtension = contentType?.preferredFilenameExtension, !preferredExtension.isEmpty
    {
      return preferredExtension.lowercased()
    }
    return nil
  }

  private static func sanitizedDisplayName(_ name: String, fileExtension: String) -> String {
    let lastPathComponent = (name as NSString).lastPathComponent
    let withoutControls = lastPathComponent.components(separatedBy: .controlCharacters).joined()
    let trimmed = withoutControls.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
    if trimmed.isEmpty { return "Untitled.\(fileExtension)" }
    let currentExtension = (trimmed as NSString).pathExtension.lowercased()
    if currentExtension == fileExtension { return trimmed }
    let knownExtensions: Set<String> = [
      "pdf", "md", "markdown", "mdx", "txt", "text", "html", "htm",
      "jpg", "jpeg", "png", "heic", "heif", "webp",
    ]
    let stem =
      knownExtensions.contains(currentExtension)
      ? (trimmed as NSString).deletingPathExtension
      : trimmed
    return "\(stem).\(fileExtension)"
  }
}

private enum IntakeStagingStore {
  static let maximumFileBytes = 50 * 1024 * 1024
  static let maximumImageBytes = 25 * 1024 * 1024
  static let maximumNoteBytes = 1 * 1024 * 1024
  private static let maximumFolderSnapshotBytes = 256 * 1024
  private static let appGroupIdentifier = "3H8UVVUCP3.com.jinfang.repopress.intake"

  static func loadSyncedLibraryFolders() -> [(id: String, name: String)] {
    guard
      let groupURL = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: appGroupIdentifier
      )
    else {
      return []
    }
    let snapshotURL = groupURL.appendingPathComponent("LibraryFolders.json", isDirectory: false)
    let decoded: [SyncedLibraryFolderEntry]
    do {
      let values = try snapshotURL.resourceValues(
        forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
      )
      guard values.isRegularFile == true,
        values.isSymbolicLink != true,
        let size = values.fileSize,
        size > 0,
        size <= maximumFolderSnapshotBytes
      else {
        return []
      }
      let data = try Data(contentsOf: snapshotURL, options: [.mappedIfSafe])
      decoded = try JSONDecoder().decode([SyncedLibraryFolderEntry].self, from: data)
    } catch {
      return []
    }
    return decoded.compactMap { entry in
      let cleanName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !cleanName.isEmpty else { return nil }
      return (entry.id.uuidString, cleanName)
    }
  }

  static func stage(_ payload: IntakePayload, edits: IntakeUserEdits) async throws {
    defer {
      if case .file(let sourceURL, _, _) = payload {
        do {
          try FileManager.default.removeItem(at: sourceURL)
        } catch {
          // Best-effort temporary cleanup.
        }
      }
    }
    try Task.checkCancellation()
    let cancellation = IntakeStagingCancellation()
    let supportedEdits = edits.supportedEdits(for: payload)
    let worker = Task.detached(priority: .userInitiated) {
      try stageSynchronously(payload, edits: supportedEdits, cancellation: cancellation)
    }
    try await withTaskCancellationHandler {
      try await worker.value
    } onCancel: {
      cancellation.cancel()
      worker.cancel()
    }
  }

  private static func stageSynchronously(
    _ payload: IntakePayload,
    edits: IntakeUserEdits,
    cancellation: IntakeStagingCancellation
  ) throws {
    try cancellation.check()
    let fileManager = FileManager.default
    guard
      let groupURL = fileManager.containerURL(
        forSecurityApplicationGroupIdentifier: appGroupIdentifier
      )
    else {
      throw IntakeError.appGroupUnavailable
    }

    let inboxURL = groupURL.appendingPathComponent("Inbox", isDirectory: true)
    let identifier = UUID().uuidString
    let pendingURL = inboxURL.appendingPathComponent(".\(identifier).pending", isDirectory: true)
    let finalURL = inboxURL.appendingPathComponent(identifier, isDirectory: true)

    let folderID: String?
    let folderName: String?
    let unfiled: Bool?
    switch edits.folderChoice {
    case .preserveExisting:
      folderID = nil
      folderName = nil
      unfiled = nil
    case .unfiled:
      folderID = nil
      folderName = nil
      unfiled = true
    case .folder(let id, let name):
      folderID = id
      folderName = name
      unfiled = nil
    }
    let tags = edits.tags.isEmpty ? nil : edits.tags

    do {
      try cancellation.check()
      try fileManager.createDirectory(at: inboxURL, withIntermediateDirectories: true)
      try fileManager.createDirectory(at: pendingURL, withIntermediateDirectories: false)

      let manifest: IntakeManifest
      switch payload {
      case .webURL(let url, let defaultTitle):
        let resolvedTitle = edits.customTitle ?? defaultTitle.map { String($0.prefix(200)) }
        manifest = IntakeManifest(
          kind: .webURL,
          url: url.absoluteString,
          title: resolvedTitle,
          tags: tags,
          folderID: folderID,
          folderName: folderName,
          unfiled: unfiled,
          annotation: edits.annotation
        )
      case .rssSubscription(let url, let defaultTitle):
        let resolvedTitle = edits.customTitle ?? defaultTitle.map { String($0.prefix(200)) }
        manifest = IntakeManifest(
          kind: .rssSubscription,
          url: url.absoluteString,
          title: resolvedTitle,
          tags: tags,
          folderID: folderID,
          folderName: folderName,
          unfiled: unfiled,
          annotation: edits.annotation
        )
      case .note(let text, let defaultTitle):
        let resolvedTitle = edits.customTitle ?? defaultTitle.map { String($0.prefix(200)) }
        manifest = IntakeManifest(
          kind: .note,
          title: resolvedTitle,
          text: text,
          tags: tags,
          folderID: folderID,
          folderName: folderName,
          unfiled: unfiled,
          annotation: edits.annotation
        )
      case .file(let sourceURL, let originalFileName, let storedFileName):
        let destinationURL = pendingURL.appendingPathComponent(storedFileName)
        let needsSecurityScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
          if needsSecurityScope {
            sourceURL.stopAccessingSecurityScopedResource()
          }
        }
        try cancellation.check()
        try fileManager.copyItem(at: sourceURL, to: destinationURL)
        manifest = IntakeManifest(
          kind: .file,
          title: edits.customTitle,
          fileName: originalFileName,
          storedFileName: storedFileName,
          tags: tags,
          folderID: folderID,
          folderName: folderName,
          unfiled: unfiled,
          annotation: edits.annotation
        )
      }

      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try encoder.encode(manifest).write(
        to: pendingURL.appendingPathComponent("manifest.json"),
        options: .atomic
      )

      try cancellation.commit {
        try FileManager.default.moveItem(at: pendingURL, to: finalURL)
      }
      DistributedNotificationCenter.default().postNotificationName(
        Notification.Name("com.jinfang.repopress.intake.ready"),
        object: nil,
        userInfo: nil,
        deliverImmediately: true
      )
    } catch {
      do {
        try fileManager.removeItem(at: pendingURL)
      } catch {
        // Best-effort temporary cleanup.
      }
      throw error
    }
  }
}

// Cancellation and the atomic Inbox publication share one lock. Already published items
// remain delivered; cancellation wins whenever it acquires the lock before publication.
private final class IntakeStagingCancellation: Sendable {
  private let isCancelled = OSAllocatedUnfairLock(initialState: false)

  func cancel() {
    isCancelled.withLock { $0 = true }
  }

  func check() throws {
    try isCancelled.withLock { cancelled in
      if cancelled || Task.isCancelled { throw CancellationError() }
    }
  }

  func commit(_ publish: @Sendable () throws -> Void) throws {
    try isCancelled.withLock { cancelled in
      if cancelled || Task.isCancelled { throw CancellationError() }
      try publish()
    }
  }
}

private enum IntakePayload: Sendable {
  case webURL(url: URL, title: String?)
  case rssSubscription(url: URL, title: String?)
  case file(sourceURL: URL, originalFileName: String, storedFileName: String)
  case note(text: String, title: String?)

  var isSubscription: Bool {
    if case .rssSubscription = self { return true }
    return false
  }

  var suggestedTitle: String {
    switch self {
    case .webURL(let url, let title), .rssSubscription(let url, let title):
      let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if !trimmed.isEmpty { return String(trimmed.prefix(200)) }
      return url.host ?? url.absoluteString
    case .file(_, let originalFileName, _):
      return (originalFileName as NSString).deletingPathExtension
    case .note(let text, let title):
      let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if !trimmed.isEmpty { return String(trimmed.prefix(200)) }
      let firstLine =
        text.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty } ?? ""
      return String(firstLine.prefix(80))
    }
  }

  var previewSummary: String {
    switch self {
    case .webURL(let url, _):
      return url.absoluteString
    case .rssSubscription(let url, _):
      return ShareL10n.format("RSS 订阅：%@", url.absoluteString)
    case .file(_, let originalFileName, _):
      return originalFileName
    case .note(let text, _):
      let condensed = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return String(condensed.prefix(100))
    }
  }
}

private struct IntakeManifest: Encodable {
  enum Kind: String, Encodable {
    case webURL
    case rssSubscription
    case file
    case note
  }

  let version = 1
  let kind: Kind
  let url: String?
  let title: String?
  let text: String?
  let fileName: String?
  let storedFileName: String?
  let tags: [String]?
  let folderID: String?
  let folderName: String?
  let unfiled: Bool?
  let annotation: String?
  let createdAt: Date

  init(
    kind: Kind,
    url: String? = nil,
    title: String? = nil,
    text: String? = nil,
    fileName: String? = nil,
    storedFileName: String? = nil,
    tags: [String]? = nil,
    folderID: String? = nil,
    folderName: String? = nil,
    unfiled: Bool? = nil,
    annotation: String? = nil,
    createdAt: Date = Date()
  ) {
    self.kind = kind
    self.url = url
    self.title = title
    self.text = text
    self.fileName = fileName
    self.storedFileName = storedFileName
    self.tags = tags
    self.folderID = folderID
    self.folderName = folderName
    self.unfiled = unfiled
    self.annotation = annotation
    self.createdAt = createdAt
  }
}

private enum IntakeError: LocalizedError {
  case appGroupUnavailable
  case emptyText
  case fileTooLarge
  case imageTooLarge
  case noteTooLarge
  case unreadableItem
  case unsupportedFile
  case unsupportedItem
  case unsupportedURL

  var errorDescription: String? {
    switch self {
    case .appGroupUnavailable:
      return ShareL10n.text("无法访问 RepoPress 共享收件箱。请确认扩展已启用 App Group。")
    case .emptyText:
      return ShareL10n.text("不能保存空白文本。")
    case .fileTooLarge:
      return ShareL10n.text("文件超过 50 MB，未保存。")
    case .imageTooLarge:
      return ShareL10n.text("图片超过 25 MB，未保存。")
    case .noteTooLarge:
      return ShareL10n.text("文本超过 1 MiB，未保存。")
    case .unreadableItem:
      return ShareL10n.text("无法读取共享内容。")
    case .unsupportedFile:
      return ShareL10n.text("仅支持 PDF、Markdown、文本、HTML 和图片文件。")
    case .unsupportedItem:
      return ShareL10n.text("此内容类型无法保存。")
    case .unsupportedURL:
      return ShareL10n.text("仅支持无账号信息且不超过 16 KB 的 HTTPS 网页链接。")
    }
  }
}
