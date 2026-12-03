import AppKit
import PublishingWorkbenchCore
import SwiftUI

struct SettingsProfileBar: View {
  let profiles: [SiteProfile]
  let activeProfile: SiteProfile
  let activeProfileIDBinding: Binding<UUID>
  let activeProfileBinding: Binding<SiteProfile>
  let createProfile: () -> Void
  let duplicateActiveProfile: () -> Void
  let deletionImpact: () -> SiteProfileDeletionImpact?
  let deleteActiveProfile: (SiteProfileDeletionImpact) -> Bool
  let openBackup: () -> Void
  let recentlyDeletedProfile: RecentlyDeletedProfile?
  let restoreRecentlyDeletedProfile: () -> Void

  @State private var isProfileManagementPresented = false
  @State private var isDeleteConfirmationPresented = false
  @State private var pendingDeletionImpact: SiteProfileDeletionImpact?
  @State private var deletionReviewExpired = false

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .center, spacing: WorkbenchSpacing.control) {
        profileLabel
        profilePicker
          .frame(minWidth: 132, idealWidth: 180, maxWidth: 260)
        profileManagementButton
      }

      VStack(alignment: .leading, spacing: 4) {
        profileLabel
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .center, spacing: WorkbenchSpacing.control) {
            profilePicker
              .frame(minWidth: 110, maxWidth: .infinity)
            profileManagementButton
          }

          VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
            profilePicker
              .frame(maxWidth: .infinity)
            profileManagementButton
              .frame(maxWidth: .infinity, alignment: .trailing)
          }
        }
      }
    }
    .popover(isPresented: $isProfileManagementPresented, arrowEdge: .bottom) {
      profileManagementPopover
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("settings-profile-bar")
  }

  private var profileLabel: some View {
    Text("当前站点")
      .font(.workbenchBody.weight(.medium))
      .foregroundStyle(.workbenchSecondary)
      .fixedSize()
      .accessibilityHidden(true)
  }

  private var profilePicker: some View {
    Picker("当前站点", selection: activeProfileIDBinding) {
      ForEach(profiles) { profile in
        Text(profile.name).tag(profile.id)
      }
    }
    .labelsHidden()
    .font(.workbenchBody)
    .accessibilityLabel("当前站点")
    .accessibilityValue(activeProfile.name)
    .accessibilityIdentifier("settings-current-site-picker")
  }

  private var profileManagementButton: some View {
    Button {
      isProfileManagementPresented.toggle()
    } label: {
      Label("管理", systemImage: "ellipsis.circle")
        .labelStyle(.iconOnly)
    }
    .buttonStyle(.bordered)
    .font(.workbenchBody)
    .help("管理站点")
    .accessibilityLabel("管理站点")
    .accessibilityIdentifier("settings-manage-sites")
  }

  private var profileManagementPopover: some View {
    Form {
      Section("当前站点配置") {
        TextField("站点配置名称", text: activeProfileBinding.name)
          .accessibilityLabel("站点配置名称")
          .accessibilityValue(activeProfile.name)

        if let repositoryURL = activeProfile.localRepositoryRootURL {
          HStack(spacing: WorkbenchSpacing.control) {
            Text(verbatim: repositoryURL.path)
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
              .lineLimit(1)
              .truncationMode(.middle)
              .help(repositoryURL.path)
            Spacer(minLength: WorkbenchSpacing.tight)
            Button("在访达中显示") {
              NSWorkspace.shared.activateFileViewerSelecting([repositoryURL])
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("settings-reveal-site-repository")
          }
        }
      }

      Section {
        HStack {
          Button {
            createProfile()
          } label: {
            Label("新增", systemImage: "plus")
          }
          .accessibilityLabel("新增站点配置")

          Button {
            duplicateActiveProfile()
          } label: {
            Label("复制", systemImage: "doc.on.doc")
          }
          .accessibilityLabel("复制当前站点配置")

          Button(role: .destructive) {
            guard let impact = deletionImpact() else { return }
            pendingDeletionImpact = impact
            deletionReviewExpired = false
            isDeleteConfirmationPresented = true
          } label: {
            Label("删除", systemImage: "trash")
          }
          .disabled(profiles.count <= 1)
          .accessibilityLabel("删除当前站点配置")
        }
      }

      if deletionReviewExpired {
        AccessibleStatusMessage(
          message: String(localized: "站点或相关内容已变化，请重新检查删除范围。"),
          severity: .warning
        )
      }

      if let recentlyDeletedProfile {
        Section("最近删除") {
          Text("\(recentlyDeletedProfile.profile.name) · \(recentlyDeletedProfile.draftCount) 篇草稿")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
          Button("撤销删除", action: restoreRecentlyDeletedProfile)
        }
      }
    }
    .formStyle(.grouped)
    .padding(WorkbenchSpacing.card)
    .frame(width: 360)
    .confirmationDialog(
      "删除当前站点配置？",
      isPresented: $isDeleteConfirmationPresented,
      titleVisibility: .visible
    ) {
      if let impact = pendingDeletionImpact {
        Button("删除站点配置和 \(impact.draftCount) 篇草稿", role: .destructive) {
          deletionReviewExpired = !deleteActiveProfile(impact)
          pendingDeletionImpact = nil
        }
        Button("先检查备份…") {
          pendingDeletionImpact = nil
          isProfileManagementPresented = false
          openBackup()
        }
      }
      Button("取消", role: .cancel) {}
    } message: {
      if let impact = pendingDeletionImpact {
        Text(
          "将删除「\(impact.profileName)」的站点配置、\(impact.draftCount) 篇草稿、\(impact.versionCount) 个历史版本、\(impact.recycledDraftCount) 篇回收站文章、\(impact.snippetCount) 个站点片段及 \(impact.cleanupRequestCount) 条仓库清理记录。本次会话只能撤销最近一次站点删除，重新启动后无法在此撤销。"
        )
      }
    }
  }
}
