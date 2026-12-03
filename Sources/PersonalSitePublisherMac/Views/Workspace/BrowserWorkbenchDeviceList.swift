import SwiftUI

struct BrowserWorkbenchDeviceList: View {
  let devices: [BrowserWorkbenchDevice]
  let revoke: (String) -> Void
  var rename: ((String, String) -> Void)?
  @State private var editingDeviceID: String?
  @State private var draftDeviceName = ""

  var body: some View {
    if devices.isEmpty {
      Text("暂无在线或已记住的设备")
        .font(.workbenchBody)
        .foregroundStyle(.workbenchSecondary)
    } else {
      ViewThatFits(in: .vertical) {
        deviceRows
        ScrollView { deviceRows }
          .frame(height: 225)
      }
      .frame(maxHeight: 225)
    }
  }

  private var deviceRows: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      section("当前在线", devices: devices.filter(\.isOnline))
      section("已记住 · 离线", devices: devices.filter { !$0.isOnline })
    }
  }

  @ViewBuilder
  private func section(_ title: LocalizedStringKey, devices: [BrowserWorkbenchDevice]) -> some View
  {
    if !devices.isEmpty {
      Text(title)
        .font(.workbenchHeadline)
        .accessibilityAddTraits(.isHeader)
      ForEach(devices) { device in
        deviceRow(device)
      }
    }
  }

  private func deviceRow(_ device: BrowserWorkbenchDevice) -> some View {
    let shortID = device.profile.shortID
    let fallbackName =
      device.isLocal
      ? String(localized: "本机浏览器 \(shortID)") : String(localized: "设备 \(shortID)")
    let effectiveName = device.profile.name ?? fallbackName
    return VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      HStack(spacing: WorkbenchSpacing.control) {
        Image(systemName: device.isLocal ? "desktopcomputer" : "ipad.and.iphone")
          .font(.system(size: WorkbenchIconSize.inline))
          .foregroundStyle(device.isOnline ? WorkbenchTheme.success : WorkbenchTheme.secondaryText)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          if let label = device.profile.name {
            Text(verbatim: label)
              .lineLimit(1)
              .help(label)
          }
          Text(verbatim: fallbackName)
            .font(device.profile.name == nil ? .workbenchBody : .workbenchMetadata)
            .foregroundStyle(
              device.profile.name == nil ? Color.primary : WorkbenchTheme.secondaryText)
          if device.isOnline && device.isRemembered {
            Text("已记住")
              .font(.workbenchMetadata)
              .foregroundStyle(.workbenchSecondary)
          }
        }
        Spacer()
        if rename != nil && editingDeviceID != device.id {
          Button {
            draftDeviceName = device.profile.name ?? ""
            editingDeviceID = device.id
          } label: {
            Image(systemName: "pencil")
              .font(.system(size: WorkbenchIconSize.inline))
          }
          .buttonStyle(.borderless)
          .help("重命名设备")
          .accessibilityLabel(Text("重命名 \(effectiveName)"))
          .accessibilityIdentifier("browser-workbench-rename-" + shortID)
        }
        Button("撤销连接", role: .destructive) {
          if editingDeviceID == device.id { editingDeviceID = nil }
          revoke(device.id)
        }
        .accessibilityLabel(Text("撤销 \(effectiveName) 的连接"))
        .accessibilityIdentifier("browser-workbench-revoke-" + shortID)
      }
      if let rename, editingDeviceID == device.id {
        HStack(spacing: WorkbenchSpacing.tight) {
          TextField("设备名称（留空恢复默认）", text: $draftDeviceName)
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("设备名称")
            .onSubmit {
              rename(device.id, draftDeviceName)
              editingDeviceID = nil
            }
            .accessibilityIdentifier("browser-workbench-name-input-" + shortID)
          Button("取消") {
            editingDeviceID = nil
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("browser-workbench-cancel-name-" + shortID)
          Button("保存") {
            rename(device.id, draftDeviceName)
            editingDeviceID = nil
          }
          .workbenchProminentActionStyle()
          .controlSize(.small)
          .accessibilityIdentifier("browser-workbench-save-name-" + shortID)
        }
      }
    }
    .padding(WorkbenchSpacing.control)
    .background(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .fill(Color.primary.opacity(0.04))
    )
    .font(.workbenchBody)
  }
}
