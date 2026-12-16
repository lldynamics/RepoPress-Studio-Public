import AppKit
import PublishingDomainContracts
import QuickLook
import SwiftUI

struct RepositoryImageBrowserView: View {
  @ObservedObject var session: RepositoryImageBrowserSession
  let isWorking: Bool
  let onRefresh: () -> Void
  let onProcess: (ImageWorkbenchBatchAction) -> Void
  let duplicates: RepositoryImageDuplicateActions
  let onOpenRepositorySettings: () -> Void
  @FocusState private var galleryFocused: Bool
  @State private var isDropTargeted = false
  @State private var duplicateReview: RepositoryImageDuplicateRequest?
  @State private var listRevealID = UUID()

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header.padding(WorkbenchSpacing.page)
      if session.isLoading && session.inventory == nil {
        ProgressView("正在读取仓库图片…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let error = session.errorMessage, session.inventory == nil {
        EmptyStateView(
          title: "暂时无法读取仓库图片", message: LocalizedStringKey(error),
          systemImage: "folder.badge.questionmark", density: .compactPane,
          actionTitle: "打开仓库与发布", action: onOpenRepositorySettings
        )
      } else if session.visibleAssets.isEmpty {
        emptyState
      } else {
        images
      }
      Divider()
      statusBar
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay {
      if isDropTargeted {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.panel)
          .strokeBorder(WorkbenchTheme.brand, style: StrokeStyle(lineWidth: 2, dash: [6]))
          .padding(WorkbenchSpacing.tight)
          .allowsHitTesting(false)
      }
    }
    .dropDestination(for: URL.self) { urls, _ in
      importExternalImages(urls)
    } isTargeted: { targeted in
      isDropTargeted = targeted
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("仓库图片")
    .accessibilityIdentifier("repository-image-browser")
    .task(id: session.projectionInput) { await session.rebuildProjection() }
    .quickLookPreview($session.previewURL)
    .sheet(item: $duplicateReview) { request in
      RepositoryImageDuplicateReview(request: request, actions: duplicates) { path in
        if session.revealDuplicate(path, in: request) { listRevealID = UUID() }
        duplicateReview = nil
      }
    }
    .onChange(of: duplicateReview.map { session.accepts($0) && !isWorking } ?? true) { _, valid in
      if !valid { duplicateReview = nil }
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 12) {
      breadcrumb
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .center, spacing: 16) {
          introduction
          Spacer(minLength: 4)
          searchField.frame(minWidth: 160, maxWidth: 360)
          duplicateButton
          refreshButton
          displayPicker
        }
        VStack(alignment: .leading, spacing: 8) {
          introduction
          HStack {
            searchField
            duplicateButton.labelStyle(.iconOnly)
            refreshButton
            displayPicker
          }
        }
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) {
          scopeToggle
          Spacer(minLength: 2)
          filters
          processMenu
        }
        VStack(alignment: .leading, spacing: 8) {
          scopeToggle
          HStack {
            filters
            Spacer(minLength: 2)
            processMenu
          }
        }
      }
      if let error = session.errorMessage, session.inventory != nil {
        Label(error, systemImage: "exclamationmark.triangle")
          .font(.workbenchSupporting).foregroundStyle(WorkbenchTheme.warning)
      }
      if session.inventory?.wasTruncated == true {
        Label("图片或目录过多，当前显示部分扫描结果。", systemImage: "exclamationmark.triangle")
          .font(.workbenchSupporting).foregroundStyle(WorkbenchTheme.warning)
      }
    }
  }

  private var introduction: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(session.title).font(.workbenchPageTitle).lineLimit(1)
      Text("\(session.visibleAssets.count) 张图片")
        .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
    }
  }

  private var breadcrumb: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 5) {
        Button("全部图片") { session.scope = .all }
          .buttonStyle(.borderless)
        if case .folder(let path) = session.scope {
          let components = path.split(separator: "/").map(String.init)
          ForEach(Array(components.enumerated()), id: \.offset) { index, component in
            Image(systemName: "chevron.right").accessibilityHidden(true)
            Button(component) {
              session.scope = .folder(components.prefix(index + 1).joined(separator: "/"))
            }
            .buttonStyle(.borderless)
            .disabled(
              components.prefix(index + 1).joined(separator: "/").count
                < (session.inventory?.assetRootPath.count ?? 0))
          }
        }
      }
      .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
    }
    .accessibilityLabel("图片目录路径")
  }

  private var searchField: some View {
    HStack(spacing: WorkbenchSpacing.icon) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.workbenchSecondary)
        .accessibilityHidden(true)
      TextField("搜索文件名或仓库路径", text: $session.query)
        .textFieldStyle(.plain)
        .accessibilityLabel("搜索当前图片范围")
        .accessibilityIdentifier("repository-image-search")
      if !session.query.isEmpty {
        Button {
          session.query = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.workbenchSecondary)
            .padding(2)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help(String(localized: "清除搜索"))
        .accessibilityLabel(String(localized: "清除搜索"))
        .accessibilityIdentifier("repository-image-search-clear")
      }
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.icon)
    .background(
      WorkbenchBackgroundStyle.control,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
  }

  private var duplicateButton: some View {
    Button {
      duplicateReview = session.duplicateRequest()
    } label: {
      Label("图片查重", systemImage: "square.on.square")
    }
    .fixedSize().disabled(isWorking || !session.canCompareDuplicates)
    .help("查找当前列表中内容相同的图片")
    .accessibilityIdentifier("repository-image-duplicates")
  }

  private var refreshButton: some View {
    Button(action: onRefresh) { Label("重新扫描", systemImage: "arrow.clockwise") }
      .labelStyle(.iconOnly).disabled(session.isLoading)
      .help("重新扫描图片和目录")
      .accessibilityIdentifier("image-workbench-refresh")
  }

  private var displayPicker: some View {
    Picker("图片显示方式", selection: $session.displayMode) {
      Image(systemName: "square.grid.2x2").tag(RepositoryImageDisplayMode.grid)
      Image(systemName: "list.bullet").tag(RepositoryImageDisplayMode.list)
    }
    .pickerStyle(.segmented).labelsHidden().frame(width: 72)
    .accessibilityLabel("图片显示方式")
    .accessibilityIdentifier("repository-image-display-mode")
  }

  private var scopeToggle: some View {
    Toggle("包含子文件夹", isOn: $session.includesSubfolders)
      .toggleStyle(.checkbox)
      .disabled(!isFolderScope)
      .help(isFolderScope ? "显示此目录及子目录中的图片" : "选择文件夹后可切换子目录范围")
  }

  private var isFolderScope: Bool {
    if case .folder = session.scope { return true }
    return false
  }

  private var filters: some View {
    HStack(spacing: 8) {
      Picker("图片范围", selection: $session.filter) {
        ForEach(RepositoryImageFilter.allCases) { Text($0.title).tag($0) }
      }
      .labelsHidden().frame(maxWidth: 120)
      .accessibilityIdentifier("repository-image-filter")
      Menu {
        Picker("排序方式", selection: $session.sortOrder) {
          ForEach(RepositoryImageSortOrder.allCases) { Text($0.title).tag($0) }
        }
      } label: {
        Text(session.sortOrder.shortTitle)
      }
      .fixedSize().disabled(session.scope == .recent)
      .accessibilityLabel("图片排序")
      .accessibilityIdentifier("repository-image-sort-menu")
    }
  }

  private var processMenu: some View {
    Menu {
      Text("仅处理所选图片对应的文章附件")
      ForEach(ImageWorkbenchBatchAction.allActions) { action in
        Button {
          onProcess(action)
        } label: {
          Label(action.title, systemImage: action.systemImage)
        }
        .accessibilityIdentifier(action.accessibilityIdentifier)
      }
      Divider()
      Button("在 Finder 中显示") {
        NSWorkspace.shared.activateFileViewerSelecting(session.selectedAssets.map(\.fileURL))
      }
    } label: {
      Label("处理所选…", systemImage: "ellipsis")
    }
    .fixedSize().disabled(
      session.selectedPaths.isEmpty || isWorking || session.isLoading || session.isProjecting
    )
    .accessibilityIdentifier("repository-image-process-selection")
  }

  @ViewBuilder
  private var images: some View {
    if session.displayMode == .list {
      ScrollViewReader { reader in
        List(selection: $session.selectedPaths) {
          ForEach(session.visibleAssets) { asset in
            RepositoryImageGalleryRow(asset: asset).tag(asset.repositoryPath)
              .onDrag { makeDragItemProvider(for: asset) }
              .contextMenu { fileActions(asset) }
              .onTapGesture(count: 2) { session.previewURL = asset.fileURL }
          }
        }
        .listStyle(.inset).accessibilityLabel("仓库图片列表")
        .accessibilityIdentifier("repository-image-list")
        .onKeyPress(.space) {
          session.previewSelection()
          return .handled
        }
        .onChange(of: listRevealID) { _, _ in
          if let path = session.scrollAnchor { reader.scrollTo(path, anchor: .center) }
        }
      }
    } else {
      GeometryReader { geometry in
        // Mirror LazyVGrid's adaptive fit: n tiles need n*size + (n-1)*spacing
        // inside the horizontally padded width, so arrow keys move by real rows.
        let columns = max(
          1, Int((geometry.size.width - 40 + 16) / (session.thumbnailSize + 16)))
        ScrollView {
          LazyVGrid(
            columns: [GridItem(.adaptive(minimum: session.thumbnailSize), spacing: 16)],
            alignment: .leading, spacing: 18
          ) {
            ForEach(session.visibleAssets) { asset in
              Button {
                galleryFocused = true
                session.select(
                  asset.repositoryPath,
                  extending: NSEvent.modifierFlags.contains(.shift),
                  toggling: NSEvent.modifierFlags.contains(.command)
                )
              } label: {
                RepositoryImageGalleryTile(
                  asset: asset,
                  isSelected: session.selectedPaths.contains(asset.repositoryPath),
                  thumbnailSize: session.thumbnailSize,
                  showsSelectionBadge: session.selectedPaths.count > 1
                )
              }
              .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.card))
              .id(asset.repositoryPath)
              .onDrag { makeDragItemProvider(for: asset) }
              .contextMenu { fileActions(asset) }
              .simultaneousGesture(
                TapGesture(count: 2).onEnded { session.previewURL = asset.fileURL }
              )
              .accessibilityLabel(asset.filename)
              .accessibilityAddTraits(
                session.selectedPaths.contains(asset.repositoryPath) ? .isSelected : []
              )
              .accessibilityIdentifier(
                "repository-image-tile-\(RepositoryAccessibilityIdentifier.token(for: asset.repositoryPath))"
              )
            }
          }
          .scrollTargetLayout()
          .padding(.horizontal, WorkbenchSpacing.page).padding(.bottom, WorkbenchSpacing.page)
        }
        .modifier(RepositoryImageGridScroll(position: session.gridPosition))
        .focusable().focused($galleryFocused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
          let offset: Int
          switch direction {
          case .left: offset = -1
          case .right: offset = 1
          case .up: offset = -columns
          case .down: offset = columns
          @unknown default: return
          }
          session.moveSelection(by: offset, extending: NSEvent.modifierFlags.contains(.shift))
        }
        .onKeyPress(.space) {
          session.previewSelection()
          return .handled
        }
        .onKeyPress("a", phases: .down) { press in
          guard press.modifiers.contains(.command) else { return .ignored }
          session.selectedPaths = Set(session.visibleAssets.map(\.repositoryPath))
          return .handled
        }
      }
      .accessibilityLabel("仓库图片网格")
      .accessibilityIdentifier("repository-image-grid")
    }
  }

  private func fileActions(_ asset: RepositoryImageAsset) -> some View {
    let altStem = URL(fileURLWithPath: asset.filename).deletingPathExtension().lastPathComponent
    return Group {
      Button("预览") { session.previewURL = asset.fileURL }
      Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([asset.fileURL]) }
      Divider()
      Button("复制 Markdown 图片代码") {
        ClipboardWriter.copy(
          "![\(altStem)](\(asset.repositoryPath))",
          successMessage: String(localized: "已复制 Markdown 图片代码。"),
          announce: EditorAccessibilityAnnouncementCenter.announce
        ) { _ in }
      }
      Button("复制路径") {
        ClipboardWriter.copy(
          asset.repositoryPath,
          successMessage: String(localized: "已复制仓库路径。"),
          announce: EditorAccessibilityAnnouncementCenter.announce
        ) { _ in }
      }
    }
  }

  private func makeDragItemProvider(for asset: RepositoryImageAsset) -> NSItemProvider {
    let altStem = URL(fileURLWithPath: asset.filename).deletingPathExtension().lastPathComponent
    let markdown = "![\(altStem)](\(asset.repositoryPath))"
    let provider = NSItemProvider(object: markdown as NSString)
    provider.suggestedName = asset.filename
    provider.registerObject(asset.fileURL as NSURL, visibility: .all)
    return provider
  }

  private func importExternalImages(_ urls: [URL]) -> Bool {
    guard let inventory = session.inventory else { return false }
    let allowedExtensions: Set<String> = [
      "png", "jpg", "jpeg", "gif", "webp", "svg", "avif", "heic", "tiff", "tif",
    ]
    let imageURLs = urls.filter {
      $0.isFileURL && allowedExtensions.contains($0.pathExtension.lowercased())
    }
    guard !imageURLs.isEmpty else { return false }
    let relativeFolder: String
    if case .folder(let path) = session.scope {
      relativeFolder = path
    } else {
      relativeFolder = inventory.assetRootPath
    }
    let destinationDirectory = URL(fileURLWithPath: inventory.repositoryRootPath, isDirectory: true)
      .appendingPathComponent(relativeFolder, isDirectory: true)
    let fileManager = FileManager.default
    var didImport = false
    do {
      try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
      for sourceURL in imageURLs {
        let standardizedSource = sourceURL.standardizedFileURL
        var targetURL = destinationDirectory.appendingPathComponent(sourceURL.lastPathComponent)
        if standardizedSource == targetURL.standardizedFileURL { continue }
        let stem = targetURL.deletingPathExtension().lastPathComponent
        let ext = targetURL.pathExtension
        var suffix = 2
        while fileManager.fileExists(atPath: targetURL.path) {
          let candidateName = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
          targetURL = destinationDirectory.appendingPathComponent(candidateName)
          suffix += 1
        }
        try fileManager.copyItem(at: sourceURL, to: targetURL)
        didImport = true
      }
    } catch {
      session.errorMessage = error.localizedDescription
    }
    if didImport {
      onRefresh()
    }
    return didImport
  }

  private var emptyState: some View {
    let hasFilters = !session.query.isEmpty || session.filter != .all
    return EmptyStateView(
      title: session.inventory?.assets.isEmpty == true
        ? "图片目录中还没有图片" : (hasFilters ? "没有匹配的仓库图片" : "当前范围中暂无图片"),
      message: hasFilters
        ? "选择其他文件夹，或清除搜索和筛选后重试。" : "可选择其他文件夹，或重新扫描以查看新加入的图片。",
      systemImage: "photo.on.rectangle", density: .compactPane,
      actionTitle: hasFilters ? "清除搜索和筛选" : nil,
      action: {
        session.query = ""
        session.filter = .all
      }
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var statusBar: some View {
    HStack(spacing: 10) {
      if session.isLoading || session.isProjecting { ProgressView().controlSize(.small) }
      Text("\(session.visibleAssets.count) 张图片 · 已选择 \(session.selectedPaths.count) 张")
        .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
        .accessibilityIdentifier("repository-image-selection-status")

      if !session.visibleAssets.isEmpty {
        if session.selectedPaths.count < session.visibleAssets.count {
          Button("全选") {
            session.selectedPaths = Set(session.visibleAssets.map(\.repositoryPath))
          }
          .buttonStyle(.borderless)
          .font(.workbenchMetadata)
          .accessibilityIdentifier("repository-image-select-all")
        }
        if !session.selectedPaths.isEmpty {
          Button("取消选择") {
            session.selectedPaths.removeAll()
          }
          .buttonStyle(.borderless)
          .font(.workbenchMetadata)
          .accessibilityIdentifier("repository-image-clear-selection")
        }
      }

      Spacer(minLength: 8)
      if session.displayMode == .grid {
        Image(systemName: "square.grid.3x3").foregroundStyle(.workbenchSecondary)
        Slider(value: $session.thumbnailSize, in: 140...300)
          .frame(width: 100).accessibilityLabel("缩略图大小")
        Image(systemName: "square.grid.2x2").foregroundStyle(.workbenchSecondary)
      }
    }
    .padding(.horizontal, WorkbenchSpacing.page).padding(.vertical, WorkbenchSpacing.control)
    .background(.bar)
  }

  nonisolated static func project(
    _ assets: [RepositoryImageAsset], query: String, filter: RepositoryImageFilter,
    sortOrder: RepositoryImageSortOrder
  ) -> [RepositoryImageAsset] {
    RepositoryImageBrowserProjection.project(
      assets, query: query, filter: filter, sortOrder: sortOrder)
  }
}

private struct RepositoryImageGridScroll: ViewModifier {
  @ObservedObject var position: RepositoryImageGridPosition

  func body(content: Content) -> some View {
    content.scrollPosition(id: $position.path)
  }
}
