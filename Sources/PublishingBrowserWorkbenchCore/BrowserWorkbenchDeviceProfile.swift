import Foundation
import PublishingDomainContracts

/// Display metadata. Neither the short ID nor the name grants access.
public struct BrowserWorkbenchDeviceProfile: Codable, Equatable, Sendable {
  public let shortID: String
  public var name: String?

  public init(credentialID: String, name: String? = nil) {
    shortID = String(credentialID.prefix(8)).uppercased()
    self.name = name
  }

  public static func validatedName(_ raw: String) throws -> String? {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard name.utf8.count <= 160, name.count <= 40,
      name.unicodeScalars.allSatisfy({
        !CharacterSet.controlCharacters.contains($0) && $0.value != 0x2028 && $0.value != 0x2029
      })
    else {
      throw BrowserWorkbenchFailure(status: 400, message: "请输入不超过 40 个字符的单行设备名称。")
    }
    return name.isEmpty ? nil : name
  }
}
