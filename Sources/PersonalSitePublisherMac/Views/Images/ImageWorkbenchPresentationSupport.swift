import PublishingDomainContracts
import SwiftUI

struct JPEGComparisonFigures: View {
  let original: CGImage
  let compressed: CGImage
  let originalBytes: Int64
  let compressedBytes: Int64
  let savedBytes: Int64
  let height: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(spacing: WorkbenchSpacing.control) {
        column("原图", image: original, bytes: originalBytes)
        column("试压缩后", image: compressed, bytes: compressedBytes)
      }
      if savedBytes > 0 {
        let ratio = Double(savedBytes) / Double(originalBytes)
        Text(
          String(
            format: String(localized: "可节省 %@（%@）"),
            ByteCountFormatter.string(fromByteCount: savedBytes, countStyle: .file),
            ratio.formatted(.percent.precision(.fractionLength(0...2))))
        )
        .font(.workbenchBody.weight(.medium))
      } else {
        Text("试压缩后文件没有变小，执行时会保留原图。").font(.workbenchBody)
      }
      Text("仅预览当前文件，未修改文章或原图。")
        .font(.workbenchSupporting).foregroundStyle(.workbenchSecondary)
    }
    .accessibilityIdentifier("jpeg-comparison-figures")
  }

  private func column(_ label: LocalizedStringKey, image: CGImage, bytes: Int64) -> some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      Image(decorative: image, scale: 1).resizable().scaledToFit()
        .frame(maxWidth: .infinity).frame(height: height)
        .background(WorkbenchBackgroundStyle.subtle)
        .clipShape(RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control))
      HStack {
        Text(label)
        Spacer()
        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
          .monospacedDigit()
          .help(bytes.formatted(.byteCount(style: .file, allowedUnits: .bytes)))
      }
      .font(.workbenchSupporting)
    }
    .accessibilityElement(children: .combine)
  }
}

struct RepositoryInventoryRefreshInput: Hashable {
  let requestID: UUID
  let imageRevision: UInt64
  let profileID: UUID
  let repositoryRootPath: String
  let assetRoot: String
  let stage: ImageWorkbenchContextStage
  let resourceMode: ImageWorkbenchResourceMode
}

enum ImageWorkbenchResourceMode: String, CaseIterable, Identifiable, Hashable {
  case repository
  case manager

  var id: String { rawValue }

  var title: LocalizedStringKey {
    switch self {
    case .repository:
      return "仓库图片"
    case .manager:
      return "资源管理"
    }
  }

  var accessibilityTitle: String {
    switch self {
    case .repository:
      return String(localized: "仓库图片")
    case .manager:
      return String(localized: "资源管理")
    }
  }

  var systemImage: String {
    switch self {
    case .repository:
      return "photo.stack"
    case .manager:
      return "archivebox"
    }
  }

  var description: LocalizedStringKey {
    switch self {
    case .repository:
      return "浏览仓库中的图片、查看引用关系，并把图片加入目标文章。"
    case .manager:
      return "扫描全仓库 Markdown 引用，清理孤立资源并安全压缩大图。"
    }
  }
}

struct ImageWorkbenchResourceModePicker: View {
  @Binding var selection: ImageWorkbenchResourceMode

  var body: some View {
    Picker("图片资源", selection: $selection) {
      ForEach(ImageWorkbenchResourceMode.allCases) { mode in
        Text(mode.title).tag(mode)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .frame(maxWidth: 360)
    .padding(WorkbenchSpacing.card)
    .accessibilityLabel("图片资源")
    .accessibilityValue(selection.accessibilityTitle)
    .accessibilityIdentifier("image-workbench-resource-mode")
  }
}

enum ImageWorkbenchResourceNavigationDestination: Equatable {
  case assetResourceManager
}

enum ImageWorkbenchResourceNavigationPolicy {
  static func destination(
    for request: AssetResourceManagerNavigationRequest,
    activeProfileID: UUID,
    windowID: UUID? = nil
  ) -> ImageWorkbenchResourceNavigationDestination? {
    guard request.profileID == activeProfileID, request.windowID == windowID else { return nil }
    return .assetResourceManager
  }
}

struct ImageWorkbenchBatchCardStyle: ButtonStyle {
  let isAvailable: Bool

  func makeBody(configuration: Configuration) -> some View {
    CardBody(configuration: configuration, isAvailable: isAvailable)
  }

  private struct CardBody: View {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.workbenchAccentColor) private var accentColor
    let configuration: Configuration
    let isAvailable: Bool

    var body: some View {
      configuration.label
        .padding(.horizontal, WorkbenchSpacing.card)
        .padding(.vertical, WorkbenchSpacing.icon)
        .frame(maxWidth: .infinity)
        .background(
          isAvailable ? WorkbenchTheme.info.opacity(0.08) : Color.primary.opacity(0.025),
          in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        )
        .overlay {
          RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
            .strokeBorder(
              isFocused
                ? accentColor
                : (isAvailable ? WorkbenchTheme.info.opacity(0.18) : Color.primary.opacity(0.08)),
              lineWidth: isFocused ? 2 : 1
            )
        }
        .opacity(configuration.isPressed ? 0.75 : 1)
    }
  }
}

struct AssetResourceReplacementPickerButton: View {
  @Binding var selection: String
  let candidatePaths: [String]
  @State private var isPresented = false
  @State private var searchText = ""
  @FocusState private var isSearchFocused: Bool

  private var filteredPaths: [String] {
    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return candidatePaths }
    return candidatePaths.filter { $0.localizedCaseInsensitiveContains(trimmed) }
  }

  var body: some View {
    HStack(spacing: WorkbenchSpacing.control) {
      Text("替换为")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
      Button {
        isPresented.toggle()
      } label: {
        HStack(spacing: WorkbenchSpacing.tight) {
          Text(selection.isEmpty ? String(localized: "选择本次扫描中的资源…") : selection)
            .font(.workbenchMetadata.monospaced())
            .lineLimit(1)
            .truncationMode(.middle)
          Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: WorkbenchIconSize.indicator))
            .foregroundStyle(.workbenchSecondary)
        }
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .help(selection.isEmpty ? String(localized: "搜索并选择替换资源") : selection)
      .popover(isPresented: $isPresented, arrowEdge: .bottom) {
        popoverContent
      }
    }
  }

  private var popoverContent: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: WorkbenchSpacing.icon) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.workbenchSecondary)
          .accessibilityHidden(true)
        TextField("搜索资源路径…", text: $searchText)
          .textFieldStyle(.plain)
          .font(.workbenchBody)
          .focused($isSearchFocused)
          .accessibilityLabel("搜索替换资源路径")
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.workbenchSecondary)
              .frame(minWidth: 24, minHeight: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle())
          .help("清空搜索词")
          .accessibilityLabel("清空搜索词")
        }
      }
      .padding(WorkbenchSpacing.control)
      .background(WorkbenchBackgroundStyle.subtle)

      Divider()

      if filteredPaths.isEmpty {
        EmptyStateView(
          title: "没有匹配的资源",
          systemImage: "magnifyingglass",
          density: .compactPane
        )
        .frame(minHeight: 120)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(filteredPaths, id: \.self) { path in
              Button {
                selection = path
                isPresented = false
              } label: {
                HStack(spacing: WorkbenchSpacing.control) {
                  Text(path)
                    .font(.workbenchMetadata.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                  Spacer(minLength: 0)
                  if selection == path {
                    Image(systemName: "checkmark")
                      .font(.workbenchMetadata.weight(.semibold))
                      .foregroundStyle(WorkbenchTheme.brand)
                  }
                }
                .padding(.horizontal, WorkbenchSpacing.control)
                .padding(.vertical, WorkbenchSpacing.icon)
                .contentShape(Rectangle())
              }
              .buttonStyle(WorkbenchFocusRingButtonStyle())
              .help(path)
            }
          }
          .padding(WorkbenchSpacing.tight)
        }
        .frame(minHeight: 180, maxHeight: 280)
      }
    }
    .frame(minWidth: 360, idealWidth: 420)
    .onAppear { isSearchFocused = true }
  }
}
