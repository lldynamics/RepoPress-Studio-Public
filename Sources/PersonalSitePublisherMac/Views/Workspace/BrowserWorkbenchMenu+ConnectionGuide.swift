import AppKit
import SwiftUI
import SystemConfiguration

extension BrowserWorkbenchMenu {
  enum ConnectionScene { case nearby, remote }

  static var suggestedWiFiAddress: String? {
    guard let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty else {
      return nil
    }
    return "http://\(name).local:18463"
  }

  private var nearbyMethod: ConnectionMethod {
    if currentMethod != .proxy { return currentMethod }
    return identityID.isEmpty || (lanAddress ?? "").isEmpty ? .http : .tls
  }

  var connectionScene: Binding<ConnectionScene> {
    Binding {
      currentMethod == .proxy ? .remote : .nearby
    } set: { scene in
      method.wrappedValue = scene == .remote ? .proxy : nearbyMethod
    }
  }

  var connectionShortcuts: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Text("连接其他设备")
        .font(.workbenchHeadline)
      Button {
        let selection = nearbyMethod
        let address = httpAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let suggested = address.isEmpty ? Self.suggestedWiFiAddress : address
        method.wrappedValue = selection
        // Never replace an incomplete certificate configuration with HTTP.
        guard selection == .http, let suggested else {
          showingDevices = true
          return
        }
        httpAddress = suggested
        startPairing(address: suggested, identity: nil, http: true)
      } label: {
        Label("同一 Wi-Fi 快捷连接", systemImage: "wifi")
          .frame(maxWidth: .infinity)
      }
      .accessibilityIdentifier("browser-workbench-pair-wifi")
      if nearbyMethod == .http {
        plainHTTPWarning
      }
      Button {
        method.wrappedValue = .proxy
        showingDevices = true
      } label: {
        Label("跨网络远程写作", systemImage: "globe")
          .frame(maxWidth: .infinity)
      }
      .accessibilityIdentifier("browser-workbench-pair-remote")
      pairingScopeHint
      if browser.running { connectionChangeHint }
    }
    .disabled(browserActionsDisabled)
  }

  var plainHTTPWarning: some View {
    Text("HTTP 会明文传输工作区内容和设备凭据。请仅在自己的可信局域网使用。")
      .font(.workbenchMetadata)
      .foregroundStyle(WorkbenchTheme.warning)
      .fixedSize(horizontal: false, vertical: true)
  }

  var pairingScopeHint: some View {
    Text("配对设备可以访问当前站点的文章、图片和页面，以及此工作区的资料库和 RSS，并可确认单篇发布。")
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  var connectionChangeHint: some View {
    Text("换用其他地址或证书生成配对码会断开现有连接。")
      .font(.workbenchMetadata)
      .foregroundStyle(.workbenchSecondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  var quickPairContext: some View {
    let nearby =
      hasActiveDeviceConnection ? browser.activeConnectionCanRemember : currentMethod != .proxy
    let http = hasActiveDeviceConnection ? browser.activeRemoteOrigin?.scheme == "http" : directHTTP
    return VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      if nearby {
        Label("同一 Wi-Fi 快捷连接", systemImage: "wifi")
      } else {
        Label("跨网络远程写作", systemImage: "globe")
      }
      if let origin = browser.activeRemoteOrigin {
        Text(verbatim: origin.absoluteString)
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      if http { plainHTTPWarning }
      if browser.running && !hasActiveDeviceConnection { connectionChangeHint }
    }
    .font(.workbenchBody)
  }

  var pairingSuccess: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      Label("设备配对成功", systemImage: "checkmark.circle")
        .font(.workbenchBody)
        .foregroundStyle(WorkbenchTheme.success)
        .accessibilityIdentifier("browser-workbench-pairing-success")
      if browser.activeConnectionCanRemember {
        Text("在个人设备上可点“记住此设备”。手机或平板可从浏览器的分享菜单选择“添加到主屏幕”。")
      } else {
        Text("远程连接仅限本次会话。可将工作台添加到主屏幕，下次打开时如有提示请重新扫码。")
      }
    }
    .font(.workbenchMetadata)
    .foregroundStyle(.workbenchSecondary)
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// Detect an installation, never infer that Serve is running or authorized.
struct BrowserWorkbenchRemoteWritingGuide: View {
  let pasteboard: NSPasteboard
  @State private var executable: String?
  @State private var copied = false

  private var command: String {
    "\(executable ?? "tailscale") serve \(BrowserWorkbenchController.forwardingPort)"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      if executable != nil {
        Label("已在本机找到 Tailscale", systemImage: "checkmark.circle")
      } else {
        Text("未在常用位置找到 Tailscale。可安装并登录，或使用已有的 HTTPS 代理。")
      }
      Text("两台设备登录同一 Tailscale 网络后，在 Mac 终端运行以下命令，再填入返回的 HTTPS 地址。")
        .foregroundStyle(.workbenchSecondary)
      Text(verbatim: command)
        .font(.workbenchMetadata.monospaced())
        .textSelection(.enabled)
      Button {
        pasteboard.clearContents()
        copied = pasteboard.setString(command, forType: .string)
      } label: {
        if copied {
          Label("已复制", systemImage: "checkmark")
        } else {
          Label("复制 Tailscale 命令", systemImage: "doc.on.doc")
        }
      }
      .accessibilityIdentifier("browser-workbench-copy-tailscale-command")
      Text("已有 HTTPS 代理时，将入口转发到本机 127.0.0.1:18461。")
        .foregroundStyle(.workbenchSecondary)
    }
    .font(.workbenchMetadata)
    .fixedSize(horizontal: false, vertical: true)
    .onAppear {
      copied = false
      executable = [
        "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale",
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        "~/Applications/Tailscale.app/Contents/MacOS/Tailscale",
      ].first { path in
        FileManager.default.isExecutableFile(atPath: (path as NSString).expandingTildeInPath)
      }
    }
  }
}
