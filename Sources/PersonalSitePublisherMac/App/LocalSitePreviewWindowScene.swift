import PublishingWorkbenchCore
import SwiftUI

/// A single shared preview window leaves every workspace window interactive.
struct LocalSitePreviewWindowScene: Scene {
  static let id = "local-site-preview"

  @ObservedObject var coordinator: WorkbenchLaunchCoordinator
  let accentPalette: WorkbenchAccentPalette
  let appearanceMode: WorkbenchAppearanceMode

  var body: some Scene {
    Window("本地站点预览", id: Self.id) {
      Group {
        if let store = coordinator.store {
          LocalSitePreviewWindowContent(store: store)
        } else if coordinator.phase == .needsDataRoot {
          EmptyStateView(
            title: "请先完成工作区设置",
            message: "在主窗口选择或新建数据文件夹后，即可开启本地站点预览。",
            systemImage: "safari"
          )
        } else if case .preparing(let message) = coordinator.phase {
          WorkbenchDataRootProgressView(message: message)
        } else {
          WorkbenchDataRootProgressView(message: String(localized: "正在准备本地站点预览…"))
        }
      }
      .workbenchTypography()
      .frame(minWidth: 700, minHeight: 460)
      .tint(accentPalette.tint)
      .environment(\.workbenchAccentColor, accentPalette.color)
      .environment(\.workbenchProminentActionFill, accentPalette.prominentActionFill)
      .preferredColorScheme(appearanceMode.colorScheme)
      .task { await coordinator.start() }
    }
    .defaultSize(width: 900, height: 680)
    .windowResizability(.contentMinSize)
  }
}

private struct LocalSitePreviewWindowContent: View {
  let store: WorkbenchStore
  @StateObject private var state: WorkbenchLocalSitePreviewFeatureFacade

  init(store: WorkbenchStore) {
    self.store = store
    _state = StateObject(wrappedValue: WorkbenchLocalSitePreviewFeatureFacade(store: store))
  }

  var body: some View {
    // Closing this window releases its presentation, not the store's server.
    LocalSitePreviewPanelView(store: store, state: state)
  }
}
