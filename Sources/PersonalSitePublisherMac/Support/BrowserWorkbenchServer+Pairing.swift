import Foundation
import PublishingBrowserWorkbenchCore
import PublishingDomainContracts

extension BrowserWorkbenchServer {
  func localPairingURL() throws -> URL { try makePairingLink(remote: false).url }
  func remotePairingURL() throws -> URL { try remotePairingLink().url }

  func remotePairingLink() throws -> BrowserWorkbenchAccess.PairingLink {
    try makePairingLink(remote: true)
  }

  private func makePairingLink(remote: Bool) throws -> BrowserWorkbenchAccess.PairingLink {
    guard let link = try access?.makePairingLink(remote: remote) else {
      throw BrowserWorkbenchFailure(status: 503, message: "请先启动浏览器工作台。")
    }
    return link
  }

  func pairBrowser(code: String?, origin: String?, name: String?, peer: String) throws
    -> BrowserWorkbenchHTTPResponse
  {
    let deviceName = name.flatMap { rawName -> String? in
      do {
        return try BrowserWorkbenchDeviceProfile.validatedName(rawName)
      } catch {
        return nil
      }
    }
    guard let code, let origin,
      let token = try access?.pair(code: code, origin: origin, deviceName: deviceName, peer: peer),
      let profile = access?.sessionDeviceProfile(authorization: "Bearer " + token)
    else {
      throw BrowserWorkbenchFailure(status: 401, message: "配对链接无效。")
    }
    let reply = try BrowserWorkbenchHTTPResponse.json([
      "token": token, "device": profile.browserFields,
    ])
    if origin == access?.remoteOrigin { onPairingAccepted?(code) }
    return reply
  }
}
