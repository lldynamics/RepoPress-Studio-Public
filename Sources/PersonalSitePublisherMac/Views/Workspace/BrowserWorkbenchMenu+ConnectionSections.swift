import AppKit
import CoreImage
import PublishingBrowserWorkbenchCore
import SwiftUI

extension BrowserWorkbenchMenu {
  func messageBanner(_ message: String) -> some View {
    let isError = browser.connectionRecovery != nil
    let tone = isError ? WorkbenchTheme.risk : WorkbenchTheme.info
    return VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack(alignment: .top, spacing: WorkbenchSpacing.icon) {
        Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
          .font(.system(size: WorkbenchIconSize.inline))
          .foregroundStyle(tone)
          .accessibilityHidden(true)
        Text(verbatim: message)
          .font(.workbenchBody)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button {
          browser.dismissMessage()
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: WorkbenchIconSize.indicator))
            .foregroundStyle(.workbenchSecondary)
            .frame(minWidth: 24, minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle())
        .help("关闭提示")
        .accessibilityLabel(Text("关闭提示"))
        .accessibilityIdentifier("browser-workbench-dismiss-message")
      }
      connectionRecoveryAction
    }
    .padding(WorkbenchSpacing.control)
    .background(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .fill(tone.opacity(0.10))
    )
  }

  @ViewBuilder
  var footerSection: some View {
    if confirmingStop && browser.running {
      stopConfirmation
    } else {
      HStack(spacing: WorkbenchSpacing.control) {
        Button {
          dismiss()
          NSApp.activate(ignoringOtherApps: true)
          if let openSettingsAction {
            openSettingsAction()
          } else {
            let openAction = environmentOpenSettings
            SettingsNavigation.open(destination: nil) {
              openAction()
            }
          }
        } label: {
          Label("设置…", systemImage: "gearshape")
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("browser-workbench-open-settings")

        if browser.running {
          Button("停止浏览器服务") { confirmingStop = true }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("browser-workbench-stop")
        }
        Spacer()
        Button("退出") { NSApp.terminate(nil) }
          .buttonStyle(.borderless)
      }
    }
  }

  var deviceOverview: some View {
    let online = browser.devices.filter(\.isOnline).count
    let remembered = browser.devices.filter(\.isRemembered).count
    let onlineLabel = String(localized: "\(online.formatted()) 台在线")
    let rememberedLabel = String(localized: "\(remembered.formatted()) 台已记住")
    return Button {
      showingDeviceManagement.toggle()
      if showingDeviceManagement { showingDevices = false }
    } label: {
      HStack(spacing: WorkbenchSpacing.control) {
        Image(systemName: "laptopcomputer.and.iphone")
        Text(verbatim: onlineLabel)
        Text("·")
          .accessibilityHidden(true)
        Text(verbatim: rememberedLabel)
        Spacer()
        Image(systemName: showingDeviceManagement ? "chevron.down" : "chevron.right")
          .accessibilityHidden(true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .font(.workbenchBody)
    .buttonStyle(.borderless)
    .accessibilityLabel(Text(verbatim: onlineLabel + " · " + rememberedLabel))
    .accessibilityHint(Text("管理设备"))
    .accessibilityIdentifier("browser-workbench-device-overview")
  }

  var stopConfirmation: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Text("停止后，本机浏览器和其他设备会断开。临时会话和未使用的配对码会失效。已记住的设备可在相同连接重新启用后重连。")
        .font(.workbenchBody)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("browser-workbench-stop-impact")
      HStack {
        Button("取消") { confirmingStop = false }
          .accessibilityIdentifier("browser-workbench-cancel-stop")
        Button("停止浏览器服务", role: .destructive) {
          confirmingStop = false
          browser.stop()
        }
        .accessibilityIdentifier("browser-workbench-confirm-stop")
      }
    }
  }

  var serviceStatusTitle: String {
    if browser.starting { return String(localized: "服务正在启动…") }
    if !browser.running { return String(localized: "已停止") }
    return hasActiveDeviceConnection
      ? String(localized: "已启用远程访问") : String(localized: "仅本机可用")
  }

  var serviceStatus: some View {
    let status = serviceStatusTitle
    return HStack(spacing: WorkbenchSpacing.control) {
      Text("浏览器服务").accessibilityHidden(true)
      Spacer()
      Label {
        Text(verbatim: status)
      } icon: {
        if browser.starting {
          ProgressView().controlSize(.small)
            .accessibilityHidden(true)
        } else {
          Image(systemName: browser.running ? "circle.fill" : "circle")
            .foregroundStyle(
              browser.running ? WorkbenchTheme.success : WorkbenchTheme.secondaryText)
        }
      }
      .accessibilityLabel(Text("浏览器服务"))
      .accessibilityValue(Text(verbatim: status))
      .accessibilityIdentifier("browser-workbench-service-status")
    }
    .font(.workbenchBody)
    .foregroundStyle(.workbenchSecondary)
  }

  @ViewBuilder
  var connectionRecoveryAction: some View {
    switch browser.connectionRecovery {
    case .retry:
      Button("重试连接") {
        Task {
          await browser.retryConnection(coordinator)
          if browser.pairingURL != nil {
            showingDevices = false
            showingDeviceManagement = false
          }
        }
      }
      .disabled(browserActionsDisabled)
      .accessibilityIdentifier("browser-workbench-retry-connection")
    case .settings:
      if !showingDevices {
        Button("检查连接配置") { showingDevices = true }
          .accessibilityIdentifier("browser-workbench-check-connection-settings")
      }
    case nil:
      EmptyView()
    }
  }

  func pairingResult(_ link: BrowserWorkbenchAccess.PairingLink) -> some View {
    let url = link.url
    return VStack(spacing: WorkbenchSpacing.control) {
      if let qr = Self.qrImage(url) {
        Image(nsImage: qr).interpolation(.none).resizable().frame(width: 156, height: 156)
          .accessibilityLabel("设备配对二维码")
          .accessibilityIdentifier("browser-workbench-pairing-qr")
      }
      Text("用另一台设备扫码，或在浏览器中打开一次性链接。")
        .font(.workbenchMetadata)
        .foregroundStyle(.workbenchSecondary)
        .multilineTextAlignment(.center)
      if let host = url.host() {
        let portSuffix = url.port.map { ":\($0)" } ?? ""
        Text(verbatim: "\(url.scheme ?? "https")://\(host)\(portSuffix)")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      TimelineView(.periodic(from: .now, by: 1)) { _ in
        let duration = ContinuousClock.Instant.now.duration(to: link.expiresAt).components
        let seconds = max(0, duration.seconds + (duration.attoseconds > 0 ? 1 : 0))
        let time = String(format: "%lld:%02lld", seconds / 60, seconds % 60)
        Text("有效期剩余 \(time)")
          .font(.workbenchBody.monospacedDigit())
          .foregroundStyle(.workbenchSecondary)
          .accessibilityIdentifier("browser-workbench-pairing-countdown")
      }
      Button {
        guard browser.pairingURL == url else { return }
        pasteboard.clearContents()
        if pasteboard.setString(url.absoluteString, forType: .string) {
          copiedPairingURL = url
        }
      } label: {
        if copiedPairingURL == url {
          Label("已复制", systemImage: "checkmark")
        } else {
          Label("复制一次性配对链接", systemImage: "doc.on.doc")
        }
      }
      .accessibilityIdentifier("browser-workbench-copy-pairing-link")
    }
    .padding(WorkbenchSpacing.card)
    .frame(maxWidth: .infinity)
    .background(
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
        .fill(Color.primary.opacity(0.04))
    )
  }

  func generatePairingFromSettings() {
    startPairing(
      address: configuredAddress, identity: currentMethod == .tls ? identityID : nil,
      http: currentMethod == .http)
  }

  func startPairing(address: String, identity: String?, http: Bool) {
    Task {
      await browser.connect(
        coordinator, remote: true, address: address, lanIdentityID: identity, directHTTP: http)
      if browser.pairingURL != nil {
        showingDevices = false
        showingDeviceManagement = false
      }
    }
  }

  func loadLANIdentities(quietIfEmpty: Bool) {
    do {
      identities = try BrowserWorkbenchLANIdentity.available()
      if quietIfEmpty {
        identityMessage = nil
      } else {
        identityMessage = identities.isEmpty ? String(localized: "未找到可用的本机证书及私钥。") : nil
      }
    } catch {
      if !quietIfEmpty {
        identityMessage = error.localizedDescription
      }
    }
  }

  var connectionSettings: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      Picker("连接场景", selection: connectionScene) {
        Text("同一 Wi-Fi").tag(ConnectionScene.nearby)
        Text("跨网络远程写作").tag(ConnectionScene.remote)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .accessibilityLabel("连接场景")
      .accessibilityIdentifier("browser-workbench-connection-scene")
      if currentMethod == .proxy {
        BrowserWorkbenchRemoteWritingGuide(pasteboard: pasteboard)
      } else {
        Text("让手机或平板与 Mac 连接同一可信网络，然后扫码。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
        Toggle(
          "使用本机 HTTPS 证书",
          isOn: Binding(
            get: { currentMethod == .tls },
            set: { method.wrappedValue = $0 ? .tls : .http })
        )
        .accessibilityIdentifier("browser-workbench-wifi-https")
      }
      if currentMethod == .http {
        plainHTTPWarning
      } else if currentMethod == .tls {
        Text("输入带端口的局域网地址，例如 https://studio.local:18462。设备须信任与此名称匹配的证书。")
          .font(.workbenchBody).foregroundStyle(.workbenchSecondary)
        Button(identities.isEmpty ? "选择钥匙串中的服务器证书" : "刷新钥匙串证书") {
          loadLANIdentities(quietIfEmpty: false)
        }
        if !identities.isEmpty {
          Picker("服务器证书", selection: $identityID) {
            Text("请选择").tag("")
            ForEach(identities) { item in Text(verbatim: item.name).tag(item.id) }
          }
        } else if !identityID.isEmpty {
          Text("已记住上次选择的证书，可点击上方按钮读取详情。")
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
        }
        if let identityMessage { Text(verbatim: identityMessage).font(.workbenchBody) }
      }
      Group {
        switch currentMethod {
        case .http:
          TextField("设备访问地址", text: $httpAddress)
            .accessibilityLabel("设备访问地址")
        case .tls:
          TextField(
            "设备访问的 HTTPS 地址",
            text: Binding(get: { lanAddress ?? remoteAddress }, set: { lanAddress = $0 })
          )
          .accessibilityLabel("设备访问的 HTTPS 地址")
        case .proxy:
          TextField("设备访问的 HTTPS 地址", text: $remoteAddress)
            .accessibilityLabel("设备访问的 HTTPS 地址")
        }
      }
      .textFieldStyle(.roundedBorder)
      if currentMethod == .http {
        Text("扫码后无法打开时，改用这台 Mac 的局域网 IP 和端口，例如 http://192.168.1.20:18463。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      pairingScopeHint
      if browser.running { connectionChangeHint }
      Button("生成配对码", action: generatePairingFromSettings)
        .disabled(browserActionsDisabled || !hasConnectionSettings)
        .accessibilityIdentifier("browser-workbench-pair-from-settings")
      if currentMethod == .tls {
        DisclosureGroup("受信任设备权限") {
          trustedLANAutoApprovalToggles
        }
      }
      if browser.running || browser.hasRememberedDevices {
        Button("撤销所有设备连接") { browser.revoke() }
      }
    }
    .disabled(browser.starting)
  }

  @ViewBuilder
  var trustedLANAutoApprovalToggles: some View {
    Toggle("受信任局域网设备自动允许构建检查", isOn: $autoApproveBuild)
      .font(.workbenchBody)
      .disabled(currentMethod != .tls)
      .accessibilityIdentifier("browser-workbench-auto-approve-build")
    Toggle("受信任局域网设备自动允许切换站点", isOn: $autoApproveSiteSwitch)
      .font(.workbenchBody)
      .disabled(currentMethod != .tls)
      .accessibilityIdentifier("browser-workbench-auto-approve-site-switch")
  }

  static func qrImage(_ url: URL) -> NSImage? {
    guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    filter.setValue(Data(url.absoluteString.utf8), forKey: "inputMessage")
    guard let matrix = filter.outputImage else { return nil }
    let quietZone = matrix.extent.insetBy(dx: -4, dy: -4)
    let code = matrix.composited(over: CIImage(color: .white).cropped(to: quietZone))
    guard let pixels = CIContext().createCGImage(code, from: quietZone) else { return nil }
    return NSImage(cgImage: pixels, size: quietZone.size)
  }
}
