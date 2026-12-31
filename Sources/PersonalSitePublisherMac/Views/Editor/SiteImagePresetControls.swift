import SwiftUI

struct SiteImagePresetControls: View {
  @AppStorage private var edge: Int
  @AppStorage private var quality: Int
  @AppStorage private var unique: Bool

  static func key(_ id: UUID) -> String { "imageImport.\(id.uuidString)" }

  init(profileID: UUID) {
    let base = Self.key(profileID)
    _edge = AppStorage(wrappedValue: 0, base + ".edge")
    _quality = AppStorage(wrappedValue: 0, base + ".quality")
    _unique = AppStorage(wrappedValue: false, base + ".unique")
  }

  var body: some View {
    Menu {
      Picker("静态 JPEG 与 PNG 长边", selection: $edge) {
        Text("原尺寸").tag(0)
        ForEach([1280, 1920, 2560], id: \.self) { size in
          Text(verbatim: "\(size) px").tag(size)
        }
      }
      Picker("JPEG 质量", selection: $quality) {
        Text("仅缩放时重编码").tag(0)
        ForEach([75, 85, 95], id: \.self) { percent in
          Text(verbatim: "\(percent)%").tag(percent)
        }
      }
      Toggle("生成唯一文件名", isOn: $unique)
    } label: {
      Label("本站图片导入", systemImage: "photo.badge.plus")
    }
    .help("本站图片导入")
    .accessibilityLabel("本站图片导入")
  }
}
