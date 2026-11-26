import AppKit
import UniformTypeIdentifiers

enum KnowledgeSelectionPanel {
  @MainActor
  static func chooseSource() async -> URL? {
    (await chooseSources()).first
  }

  @MainActor
  static func chooseSources() async -> [URL] {
    #if DEBUG || SCREENSHOT_CAPTURE_BUILD
      let environment = ProcessInfo.processInfo.environment
      if environment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_KNOWLEDGE_IMPORT_FIXTURE"] == "1" {
        guard environment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_DEMO"] == "1",
          environment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_UI_TEST"] == "1",
          let root = environment["PERSONAL_SITE_PUBLISHER_SCREENSHOT_KNOWLEDGE_ROOT"],
          root.hasPrefix("/")
        else { return [] }
        let source = URL(fileURLWithPath: root, isDirectory: true)
          .appendingPathComponent("accessibility-import.txt")
        return FileManager.default.fileExists(atPath: source.path) ? [source] : []
      }
    #endif
    let panel = NSOpenPanel()
    panel.title = String(localized: "选择要加入资料库的文件或文件夹")
    panel.prompt = String(localized: "生成导入预览")
    panel.message = String(
      localized: "支持 JPEG、PNG、HEIC 图片、Markdown、文本、HTML、PDF、EPUB、DOCX、RTF、BibTeX/RIS 和包含这些文件的文件夹。"
    )
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    var types: [UTType] = [
      .jpeg,
      .png,
      .heic,
      .pdf,
      .plainText,
      .html,
      .rtf,
      .epub,
      .folder,
    ]
    for ext in ["docx", "bib", "ris"] {
      if let extra = UTType(filenameExtension: ext) {
        types.append(extra)
      }
    }
    panel.allowedContentTypes = types
    return await WindowSheetPresenter.response(to: panel) == .OK ? panel.urls : []
  }
}
