import AppKit
import Foundation
import PublishingWorkbenchCore
import SwiftUI
import UniformTypeIdentifiers

#if canImport(Darwin)
  import Darwin
#endif

enum MarkdownOutlineSectionAction {
  case moveUp
  case moveDown
  case promoteSubtree
  case demoteSubtree
  case toggleBodyFold
  case duplicate
  case delete
  case copyAnchorLink
  case expandWithAI
  case condenseWithAI
}

struct MarkdownOutlinePopover: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let items: [MarkdownOutlineItem]
  let activeItemID: String?
  @Binding var collapsedItemIDs: Set<String>
  let foldedBodyHeadingLocations: Set<Int>
  let canFoldBody: (MarkdownOutlineItem) -> Bool
  let canPromoteSubtree: (MarkdownOutlineItem) -> Bool
  let canDemoteSubtree: (MarkdownOutlineItem) -> Bool
  let isPinned: Bool
  let width: CGFloat
  let fillsAvailableHeight: Bool
  let dockSide: MarkdownOutlineDockSide
  let onSetDockSide: ((MarkdownOutlineDockSide) -> Void)?
  let documentID: UUID
  let bodyRevision: UInt64
  let isSnapshotCurrent: Bool
  let canUseAI: Bool
  let onSelect: (MarkdownOutlineItem) -> Void
  let onAction: (MarkdownOutlineSectionAction, MarkdownOutlineItem) -> Void
  let onMove:
    (MarkdownOutlineItem, MarkdownOutlineItem, MarkdownOutlineDropPlacement, UInt64) -> Bool
  let onTogglePinned: () -> Void
  let onClose: () -> Void
  @State private var dragNamespace: String
  @State private var targetedItemID: String?
  @State private var rowHeights: [String: CGFloat] = [:]

  init(
    items: [MarkdownOutlineItem],
    activeItemID: String?,
    collapsedItemIDs: Binding<Set<String>>,
    foldedBodyHeadingLocations: Set<Int> = [],
    canFoldBody: @escaping (MarkdownOutlineItem) -> Bool = { _ in false },
    canPromoteSubtree: @escaping (MarkdownOutlineItem) -> Bool = { $0.level > 1 },
    canDemoteSubtree: @escaping (MarkdownOutlineItem) -> Bool = { $0.level < 6 },
    isPinned: Bool,
    width: CGFloat = 280,
    fillsAvailableHeight: Bool? = nil,
    dockSide: MarkdownOutlineDockSide = .right,
    onSetDockSide: ((MarkdownOutlineDockSide) -> Void)? = nil,
    documentID: UUID = UUID(),
    bodyRevision: UInt64 = 0,
    isSnapshotCurrent: Bool = true,
    canUseAI: Bool = false,
    onSelect: @escaping (MarkdownOutlineItem) -> Void,
    onAction: @escaping (MarkdownOutlineSectionAction, MarkdownOutlineItem) -> Void,
    onMove:
      @escaping (
        MarkdownOutlineItem,
        MarkdownOutlineItem,
        MarkdownOutlineDropPlacement,
        UInt64
      ) -> Bool = { _, _, _, _ in false },
    onTogglePinned: @escaping () -> Void,
    onClose: @escaping () -> Void,
    dragNamespace: String = UUID().uuidString
  ) {
    self.items = items
    self.activeItemID = activeItemID
    self._collapsedItemIDs = collapsedItemIDs
    self.foldedBodyHeadingLocations = foldedBodyHeadingLocations
    self.canFoldBody = canFoldBody
    self.canPromoteSubtree = canPromoteSubtree
    self.canDemoteSubtree = canDemoteSubtree
    self.isPinned = isPinned
    self.width = width
    self.fillsAvailableHeight = fillsAvailableHeight ?? isPinned
    self.dockSide = dockSide
    self.onSetDockSide = onSetDockSide
    self.documentID = documentID
    self.bodyRevision = bodyRevision
    self.isSnapshotCurrent = isSnapshotCurrent
    self.canUseAI = canUseAI
    self.onSelect = onSelect
    self.onAction = onAction
    self.onMove = onMove
    self.onTogglePinned = onTogglePinned
    self.onClose = onClose
    self._dragNamespace = State(initialValue: dragNamespace)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          Label("文章大纲", systemImage: "list.bullet.indent")
            .font(.workbenchHeadline)
          Text(String(localized: "章节 \(items.count)"))
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }

        Spacer(minLength: 4)

        if let onSetDockSide {
          Menu {
            Button {
              onSetDockSide(.left)
            } label: {
              Label("大纲停靠左侧", systemImage: dockSide == .left ? "checkmark" : "sidebar.left")
            }
            Button {
              onSetDockSide(.right)
            } label: {
              Label("大纲停靠右侧", systemImage: dockSide == .right ? "checkmark" : "sidebar.right")
            }
          } label: {
            Image(systemName: dockSide == .left ? "sidebar.left" : "sidebar.right")
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .fixedSize()
          .help(String(localized: "大纲位置"))
          .accessibilityLabel("大纲位置")
          .accessibilityValue(dockSide == .left ? Text("大纲停靠左侧") : Text("大纲停靠右侧"))
          .accessibilityIdentifier("markdown-outline-position")
        }

        Button(action: onTogglePinned) {
          Image(systemName: isPinned ? "pin.fill" : "pin")
        }
        .buttonStyle(.borderless)
        .help(isPinned ? String(localized: "取消固定大纲") : String(localized: "固定大纲"))
        .accessibilityLabel(isPinned ? "取消固定大纲" : "固定大纲")

        Button(action: onClose) {
          Image(systemName: "xmark")
        }
        .buttonStyle(.borderless)
        .help(String(localized: "关闭文章大纲"))
        .accessibilityLabel("关闭文章大纲")
      }
      .padding(.horizontal, WorkbenchSpacing.content)
      .padding(.vertical, WorkbenchSpacing.card)

      Divider()

      if items.isEmpty {
        VStack(spacing: 8) {
          Image(systemName: "text.badge.plus")
            .font(.system(size: WorkbenchIconSize.section, weight: .medium))
            .foregroundStyle(.workbenchSecondary)
          Text("还没有可导航的标题")
            .font(.workbenchHeadline)
          Text("在正文中添加 ## 或 ### 标题后，就能从这里快速跳转。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .multilineTextAlignment(.center)
        }
        .padding(WorkbenchSpacing.spacious)
        .frame(maxWidth: .infinity, minHeight: 150)
      } else {
        ScrollView {
          LazyVStack(spacing: 2) {
            ForEach(visibleItems) { item in
              outlineRow(item)
            }
          }
          .padding(WorkbenchSpacing.control)
        }
        .frame(maxHeight: fillsAvailableHeight ? .infinity : 360)
      }
    }
    .frame(width: width)
    .frame(maxHeight: fillsAvailableHeight ? .infinity : nil, alignment: .top)
    .clipped()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("markdown-outline-popover")
    .onChange(of: items.map(\.id)) { _, itemIDs in
      collapsedItemIDs.formIntersection(itemIDs)
      rowHeights = rowHeights.filter { itemIDs.contains($0.key) }
    }
  }

  private func outlineRow(_ item: MarkdownOutlineItem) -> some View {
    HStack(spacing: 4) {
      Button {
        onSelect(item)
      } label: {
        HStack(spacing: 8) {
          Text("H\(item.level)")
            .font(.workbenchMetadata.monospaced().weight(.semibold))
            .foregroundStyle(.workbenchSecondary)
            .frame(width: 26, alignment: .leading)

          Text(item.title)
            .workbenchTruncatedTitle(item.title)

          Spacer(minLength: 8)

          if foldedBodyHeadingLocations.contains(item.headingLocation) {
            Image(systemName: "rectangle.compress.vertical")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .help(String(localized: "正文已折叠"))
              .accessibilityHidden(true)
          }

          if !item.publicRiskSummary.isClear {
            Image(systemName: "exclamationmark.triangle.fill")
              .font(.workbenchMetadata)
              .foregroundStyle(
                item.publicRiskSummary.errorCount > 0
                  ? WorkbenchTheme.risk
                  : WorkbenchTheme.warning
              )
              .help(item.publicRiskSummary.statusTitle)
              .accessibilityHidden(true)
          }
        }
        .padding(.leading, item.level == 3 ? 16 : 0)
        .padding(.horizontal, WorkbenchSpacing.control)
        .padding(.vertical, WorkbenchSpacing.control)
        .contentShape(Rectangle())
        .background {
          if item.id == activeItemID {
            RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
              .fill(workbenchAccentColor.opacity(0.18))
          }
        }
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
      .disabled(!isSnapshotCurrent)
      .accessibilityLabel(String(localized: "\(item.level) 级标题：\(item.title)"))
      .accessibilityValue(item.publicRiskSummary.statusTitle)

      outlineActionMenu(for: item)
    }
    .background {
      GeometryReader { proxy in
        Color.clear
          .onAppear { rowHeights[item.id] = proxy.size.height }
          .onChange(of: proxy.size.height) { _, height in rowHeights[item.id] = height }
      }
    }
    .overlay {
      if targetedItemID == item.id {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
          .stroke(workbenchAccentColor, lineWidth: 2)
          .allowsHitTesting(false)
      }
    }
    .draggable(dragToken(for: item))
    .contextMenu { outlineActionContents(for: item).disabled(!isSnapshotCurrent) }
    .dropDestination(for: String.self) { tokens, location in
      guard let token = tokens.first,
        canAcceptDrop(token, target: item)
      else { return false }
      let height = max(rowHeights[item.id] ?? 36, 1)
      let placement: MarkdownOutlineDropPlacement = location.y < height / 2 ? .before : .after
      return onMove(itemForToken(token), item, placement, bodyRevision)
    } isTargeted: { isTargeted in
      targetedItemID = isTargeted ? item.id : nil
    }
  }

  private func outlineActionMenu(for item: MarkdownOutlineItem) -> some View {
    Menu {
      outlineActionContents(for: item)
    } label: {
      Image(systemName: "ellipsis.circle")
        .foregroundStyle(.workbenchSecondary)
        .frame(width: 30, height: 30)
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(String(localized: "更多章节操作"))
    .accessibilityLabel(Text("更多章节操作"))
    .disabled(!isSnapshotCurrent)
  }

  @ViewBuilder
  func outlineActionContents(for item: MarkdownOutlineItem) -> some View {
    Button {
      onAction(.moveUp, item)
    } label: {
      Label {
        Text("章节上移")
      } icon: {
        Image(systemName: "arrow.up")
      }
    }
    .disabled(!canMove(item, direction: .up))

    Button {
      onAction(.moveDown, item)
    } label: {
      Label {
        Text("章节下移")
      } icon: {
        Image(systemName: "arrow.down")
      }
    }
    .disabled(!canMove(item, direction: .down))

    Button {
      onAction(.promoteSubtree, item)
    } label: {
      Label("提升章节及子标题层级", systemImage: "decrease.indent")
    }
    .disabled(!canPromoteSubtree(item))

    Button {
      onAction(.demoteSubtree, item)
    } label: {
      Label("降低章节及子标题层级", systemImage: "increase.indent")
    }
    .disabled(!canDemoteSubtree(item))

    if canFoldBody(item) {
      Button {
        onAction(.toggleBodyFold, item)
      } label: {
        if foldedBodyHeadingLocations.contains(item.headingLocation) {
          Label("展开章节正文", systemImage: "rectangle.expand.vertical")
        } else {
          Label("折叠章节正文", systemImage: "rectangle.compress.vertical")
        }
      }
    }

    if hasChildItems(item) {
      Button {
        toggleCollapsed(item)
      } label: {
        if collapsedItemIDs.contains(item.id) {
          Label {
            Text("展开子章节")
          } icon: {
            Image(systemName: "chevron.down")
          }
        } else {
          Label {
            Text("折叠子章节")
          } icon: {
            Image(systemName: "chevron.right")
          }
        }
      }
    }

    Divider()

    Button {
      onAction(.duplicate, item)
    } label: {
      Label {
        Text("复制章节")
      } icon: {
        Image(systemName: "plus.square.on.square")
      }
    }

    Button {
      onAction(.copyAnchorLink, item)
    } label: {
      Label {
        Text("复制锚点链接")
      } icon: {
        Image(systemName: "link")
      }
    }

    Divider()

    Button(role: .destructive) {
      onAction(.delete, item)
    } label: {
      Label {
        Text("删除章节")
      } icon: {
        Image(systemName: "trash")
      }
    }
    Divider()

    Button {
      onAction(.expandWithAI, item)
    } label: {
      Label("AI 扩写章节", systemImage: "sparkles")
    }
    .disabled(!canUseAI)

    Button {
      onAction(.condenseWithAI, item)
    } label: {
      Label("AI 压缩章节", systemImage: "wand.and.stars")
    }
    .disabled(!canUseAI)
  }

  func dragToken(for item: MarkdownOutlineItem) -> String {
    "markdown-outline:\(dragNamespace):\(documentID.uuidString):\(bodyRevision):\(item.id)"
  }

  func itemForToken(_ token: String) -> MarkdownOutlineItem {
    let itemID = token.split(separator: ":", maxSplits: 4).last.map(String.init) ?? ""
    return items.first(where: { $0.id == itemID }) ?? items[0]
  }

  func canAcceptDrop(_ token: String, target: MarkdownOutlineItem) -> Bool {
    guard isSnapshotCurrent else { return false }
    let components = token.split(separator: ":", maxSplits: 4).map(String.init)
    guard components.count == 5,
      components[0] == "markdown-outline",
      components[1] == dragNamespace,
      components[2] == documentID.uuidString,
      components[3] == String(bodyRevision),
      let source = items.first(where: { $0.id == components[4] })
    else { return false }
    return source.id != target.id
  }

  private var visibleItems: [MarkdownOutlineItem] {
    MarkdownOutlinePresentationPolicy.visibleItems(items, collapsedItemIDs: collapsedItemIDs)
  }

  func hasChildItems(_ item: MarkdownOutlineItem) -> Bool {
    guard let index = items.firstIndex(of: item), index + 1 < items.count else { return false }
    return items[index + 1].level > item.level
  }

  private func toggleCollapsed(_ item: MarkdownOutlineItem) {
    if !collapsedItemIDs.insert(item.id).inserted {
      collapsedItemIDs.remove(item.id)
    }
  }

  func canMove(
    _ item: MarkdownOutlineItem,
    direction: MarkdownOutlineMoveDirection
  ) -> Bool {
    guard let itemIndex = items.firstIndex(of: item) else { return false }
    let lowerBound =
      stride(from: itemIndex - 1, through: 0, by: -1)
      .first(where: { items[$0].level < item.level })
      .map { $0 + 1 }
      ?? 0
    let upperBound =
      ((itemIndex + 1)..<items.count)
      .first(where: { items[$0].level < item.level })
      ?? items.count
    let siblingIndices = (lowerBound..<upperBound).filter { items[$0].level == item.level }
    guard let siblingPosition = siblingIndices.firstIndex(of: itemIndex) else { return false }

    switch direction {
    case .up:
      return siblingPosition > siblingIndices.startIndex
    case .down:
      return siblingIndices.index(after: siblingPosition) < siblingIndices.endIndex
    }
  }
}

struct MarkdownOutlineMinimap: View {
  @Environment(\.workbenchAccentColor) private var workbenchAccentColor
  let items: [MarkdownOutlineItem]
  let activeItemID: String?
  let documentLength: Int
  let isSnapshotCurrent: Bool
  let onSelect: (MarkdownOutlineItem) -> Void
  let onReveal: () -> Void

  var displayedItems: [MarkdownOutlineItem] {
    guard items.count > 80 else { return items }
    let stride = Int(ceil(Double(items.count) / 80))
    var selected = items.enumerated().compactMap { index, item in
      index.isMultiple(of: stride) ? item : nil
    }
    if let active = items.first(where: { $0.id == activeItemID }),
      !selected.contains(active)
    {
      selected[selected.count - 1] = active
    }
    return Array(selected.prefix(80))
  }

  var body: some View {
    GeometryReader { geometry in
      let height = max(geometry.size.height - 8, 1)
      ZStack(alignment: .top) {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.badge)
          .fill(Color.primary.opacity(0.04))
          .frame(width: 8)

        ForEach(displayedItems) { item in
          Button {
            onSelect(item)
          } label: {
            Capsule()
              .fill(
                item.id == activeItemID
                  ? workbenchAccentColor : WorkbenchTheme.secondaryText.opacity(0.65)
              )
              .frame(width: item.id == activeItemID ? 8 : 6, height: 3)
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
          .disabled(!isSnapshotCurrent)
          .position(
            x: geometry.size.width / 2,
            y: 4 + normalizedOffset(item.headingLocation) * height
          )
          .help(item.title)
          .accessibilityLabel(String(localized: "跳转到标题：\(item.title)"))
          .accessibilityIdentifier("markdown-outline-minimap-\(item.id)")
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
      .onHover { isHovering in
        if isHovering { onReveal() }
      }
    }
    .frame(width: 16)
    .frame(minHeight: 80)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("文章大纲缩略图")
    .accessibilityIdentifier("markdown-outline-minimap")
  }

  func normalizedOffset(_ offset: Int) -> CGFloat {
    guard documentLength > 0 else { return 0 }
    return min(max(CGFloat(offset) / CGFloat(documentLength), 0), 1)
  }
}
