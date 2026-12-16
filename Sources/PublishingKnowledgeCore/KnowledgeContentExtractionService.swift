import Foundation
import PDFKit
import PublishingCoreSupport

package struct KnowledgeContentExtraction: Sendable {
  package var kind: KnowledgeDocumentKind
  package var title: String
  package var authors: [String]
  package var language: String?
  package var summary: String
  package var tags: [String]
  package var sections: [KnowledgeExtractedSection]
  package var warnings: [String]
  package var imageMetadata: KnowledgeImageMetadata?
  package var capturedText: String?

  package init(
    kind: KnowledgeDocumentKind,
    title: String,
    authors: [String],
    language: String?,
    summary: String,
    tags: [String],
    sections: [KnowledgeExtractedSection],
    warnings: [String],
    imageMetadata: KnowledgeImageMetadata? = nil,
    capturedText: String? = nil
  ) {
    self.kind = kind
    self.title = title
    self.authors = authors
    self.language = language
    self.summary = summary
    self.tags = tags
    self.sections = sections
    self.warnings = warnings
    self.imageMetadata = imageMetadata
    self.capturedText = capturedText
  }
}

package struct KnowledgeContentExtractionService {
  private let htmlExtractor: @Sendable (Data, String) throws -> KnowledgeContentExtraction
  private let pdfOCRService = KnowledgePDFOCRService()
  private let imageOCRService = KnowledgeImageOCRService()
  private let pdfTextRecognizer: ((PDFPage) throws -> String)?

  package init(
    htmlExtractor: @escaping @Sendable (Data, String) throws -> KnowledgeContentExtraction,
    pdfTextRecognizer: ((PDFPage) throws -> String)? = nil
  ) {
    self.htmlExtractor = htmlExtractor
    self.pdfTextRecognizer = pdfTextRecognizer
  }

  package func extract(
    data: Data,
    sourceName: String,
    fileExtension: String,
    preferredKind: KnowledgeDocumentKind?,
    options: KnowledgeImportOptions,
    execution: KnowledgeImportExecution? = nil
  ) throws -> KnowledgeContentExtraction {
    switch fileExtension.lowercased() {
    case "md", "markdown", "mdx":
      return try extractMarkdown(data: data, sourceName: sourceName)
    case "txt", "text":
      return try extractPlainText(data: data, sourceName: sourceName)
    case "html", "htm", "mhtml", "mht":
      return try htmlExtractor(data, sourceName)
    case "pdf":
      return try extractPDF(
        data: data, sourceName: sourceName, options: options, execution: execution
      )
    case "jpg", "jpeg", "png", "heic", "heif", "webp":
      return try extractImage(data: data, sourceName: sourceName, options: options)
    case "epub":
      return try KnowledgeExtendedDocumentExtraction.extractEPUB(
        data: data,
        sourceName: sourceName,
        htmlExtractor: { chapterData, chapterName in
          try KnowledgeContentExtractionHTMLAdapter.extract(
            data: chapterData,
            sourceName: chapterName,
            stripWebBoilerplate: false
          )
        }
      )
    case "docx":
      return try KnowledgeExtendedDocumentExtraction.extractDOCX(
        data: data,
        sourceName: sourceName
      )
    case "rtf":
      return try KnowledgeExtendedDocumentExtraction.extractRTF(
        data: data,
        sourceName: sourceName
      )
    case "bib", "bibtex":
      return try KnowledgeExtendedDocumentExtraction.extractBibTeX(
        data: data,
        sourceName: sourceName
      )
    case "ris":
      return try KnowledgeExtendedDocumentExtraction.extractRIS(
        data: data,
        sourceName: sourceName
      )
    default:
      if preferredKind == .webpage {
        return try htmlExtractor(data, sourceName)
      }
      throw KnowledgeLibraryError.unsupportedSource(sourceName)
    }
  }

  private func extractImage(
    data: Data,
    sourceName: String,
    options: KnowledgeImportOptions
  ) throws -> KnowledgeContentExtraction {
    let result = try imageOCRService.extract(data: data, performsOCR: options.performsImageOCR)
    let fallbackText = humanizedFilename(sourceName)
    let sections =
      result.sections.isEmpty
      ? [KnowledgeExtractedSection(text: fallbackText)]
      : result.sections
    var warnings = result.warnings
    if result.sections.isEmpty {
      warnings.append("图片未识别到文字；已仅以文件名建立本机全文检索条目。")
    }
    return KnowledgeContentExtraction(
      kind: .image,
      title: fallbackText,
      authors: [],
      language: nil,
      summary: "",
      tags: [],
      sections: sections,
      warnings: warnings,
      imageMetadata: result.metadata,
      capturedText: result.capturedText.nilIfEmpty
    )
  }

  private func extractMarkdown(data: Data, sourceName: String) throws -> KnowledgeContentExtraction
  {
    guard let source = String(data: data, encoding: .utf8) else {
      throw KnowledgeLibraryError.unreadableSource(sourceName)
    }
    let parsed = markdownFrontMatter(source)
    let title =
      parsed.values["title"]?.nilIfEmpty
      ?? firstMarkdownHeading(parsed.body)
      ?? humanizedFilename(sourceName)
    let authors = listValue(parsed.values["authors"] ?? parsed.values["author"])
    let tags = listValue(parsed.values["tags"] ?? parsed.values["tag"])
    let summary = parsed.values["summary"] ?? parsed.values["description"] ?? ""
    return KnowledgeContentExtraction(
      kind: .markdown,
      title: title,
      authors: authors,
      language: parsed.values["language"] ?? parsed.values["lang"],
      summary: summary,
      tags: tags,
      sections: markdownSections(parsed.body),
      warnings: []
    )
  }

  private func extractPlainText(data: Data, sourceName: String) throws -> KnowledgeContentExtraction
  {
    guard let text = String(data: data, encoding: .utf8) else {
      throw KnowledgeLibraryError.unreadableSource(sourceName)
    }
    return KnowledgeContentExtraction(
      kind: .text,
      title: firstNonEmptyLine(text) ?? humanizedFilename(sourceName),
      authors: [],
      language: nil,
      summary: "",
      tags: [],
      sections: [KnowledgeExtractedSection(text: text)],
      warnings: []
    )
  }

  func extractPDF(
    data: Data,
    sourceName: String,
    options: KnowledgeImportOptions,
    execution: KnowledgeImportExecution?,
    pageNumbers: Set<Int>? = nil
  ) throws -> KnowledgeContentExtraction {
    guard let document = PDFDocument(data: data) else {
      throw KnowledgeLibraryError.unreadableSource(sourceName)
    }
    guard document.pageCount <= 2_000 else {
      throw KnowledgeLibraryError.sourceLimitExceeded(sourceName)
    }
    var sections: [KnowledgeExtractedSection] = []
    var remainingTextBytes = 16 * 1_024 * 1_024
    var emptyPageCount = 0
    var ocrAttemptCount = 0
    var ocrRecognizedCount = 0
    var ocrFailureCount = 0
    var ocrFailureDiagnostics: [String] = []
    var ocrLimitSkippedCount = 0
    var pdfOCRSession = pdfOCRService.makeSession()
    for index in 0..<document.pageCount {
      if let pageNumbers, !pageNumbers.contains(index + 1) { continue }
      try Task.checkCancellation()
      try execution?.checkCancellation()
      guard let page = document.page(at: index) else {
        emptyPageCount += 1
        continue
      }
      let pageText = page.string?.trimmedForPublishing ?? ""
      if !pageText.isEmpty {
        remainingTextBytes -= pageText.utf8.count
        guard remainingTextBytes >= 0 else {
          throw KnowledgeLibraryError.sourceLimitExceeded(sourceName)
        }
        sections.append(KnowledgeExtractedSection(locator: "第 \(index + 1) 页", text: pageText))
        continue
      }

      guard options.performsPDFOCR else {
        emptyPageCount += 1
        continue
      }
      guard ocrAttemptCount < options.maximumPDFOCRPageCount else {
        emptyPageCount += 1
        ocrLimitSkippedCount += 1
        continue
      }

      ocrAttemptCount += 1
      let progress = KnowledgeImportProgress.recognizingPDFPage(
        sourceName: sourceName, pageNumber: index + 1, pageCount: document.pageCount, isRetry: false
      )
      execution?.report(progress)
      do {
        // Release Vision/PDF intermediates after every page; batching five pages
        // would retain several large rendered images and recognition results.
        let recognizedText = try autoreleasepool {
          if let pdfTextRecognizer { return try pdfTextRecognizer(page).trimmedForPublishing }
          return try pdfOCRService.recognizeText(
            in: page, pageNumber: index + 1, session: &pdfOCRSession, execution: execution,
            onRetry: {
              execution?.report(
                .recognizingPDFPage(
                  sourceName: sourceName, pageNumber: index + 1,
                  pageCount: document.pageCount, isRetry: true
                ))
            }
          ).trimmedForPublishing
        }
        try Task.checkCancellation()
        try execution?.checkCancellation()
        if recognizedText.isEmpty {
          emptyPageCount += 1
        } else {
          remainingTextBytes -= recognizedText.utf8.count
          guard remainingTextBytes >= 0 else {
            throw KnowledgeLibraryError.sourceLimitExceeded(sourceName)
          }
          ocrRecognizedCount += 1
          sections.append(
            KnowledgeExtractedSection(
              locator: "第 \(index + 1) 页（OCR）",
              text: recognizedText
            ))
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch let error as KnowledgeLibraryError where remainingTextBytes < 0 {
        throw error
      } catch {
        try execution?.checkCancellation()
        emptyPageCount += 1
        ocrFailureCount += 1
        if ocrFailureDiagnostics.count < 3 {
          let diagnostic = KnowledgePDFOCRRecoveryPolicy.diagnosticSummary(for: error)
          ocrFailureDiagnostics.append(CoreL10n.format("第 %@ 页：%@", "\(index + 1)", diagnostic))
        }
      }
    }
    withExtendedLifetime(pdfOCRSession) {}
    var warnings: [String] = []
    if ocrRecognizedCount > 0 {
      warnings.append("已在本机使用 Vision OCR 识别 \(ocrRecognizedCount) 页；原始 PDF 保持不变。")
    }
    if ocrFailureCount > 0 {
      warnings.append("有 \(ocrFailureCount) 页 OCR 处理失败，未加入检索文本。")
      warnings.append(CoreL10n.format("OCR 错误详情：%@", ocrFailureDiagnostics.joined(separator: "；")))
    }
    if ocrLimitSkippedCount > 0 {
      warnings.append(
        "OCR 最多处理 \(options.maximumPDFOCRPageCount) 页；另有 \(ocrLimitSkippedCount) 个无文字层页面未识别。")
    }
    if emptyPageCount > 0 {
      let reason = options.performsPDFOCR ? "OCR 后仍没有可识别文字" : "未启用 OCR"
      warnings.append("有 \(emptyPageCount) 页\(reason)，这些页面暂时不能检索。")
    }
    if sections.isEmpty, ocrFailureCount > 0 {
      throw KnowledgePDFOCRExtractionFailure(
        failedPageCount: ocrFailureCount, diagnostics: ocrFailureDiagnostics
      )
    }
    let title =
      (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?.nilIfEmpty
      ?? humanizedFilename(sourceName)
    let author = (document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String)?
      .nilIfEmpty
    return KnowledgeContentExtraction(
      kind: .pdf,
      title: title,
      authors: author.map { [$0] } ?? [],
      language: nil,
      summary: "",
      tags: [],
      sections: sections,
      warnings: warnings
    )
  }

  private func markdownFrontMatter(_ source: String) -> (values: [String: String], body: String) {
    let lines = source.components(separatedBy: .newlines)
    guard lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == "---" else {
      return ([:], source)
    }
    guard
      let end = lines.dropFirst().firstIndex(where: {
        $0.trimmingCharacters(in: .whitespacesAndNewlines) == "---"
      })
    else {
      return ([:], source)
    }
    var values: [String: String] = [:]
    for line in lines[1..<end] {
      guard let separator = line.firstIndex(of: ":") else { continue }
      let key = line[..<separator].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let value = line[line.index(after: separator)...]
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
      values[key] = value
    }
    return (values, lines[(end + 1)...].joined(separator: "\n"))
  }

  private func markdownSections(_ source: String) -> [KnowledgeExtractedSection] {
    var sections: [KnowledgeExtractedSection] = []
    var headings: [Int: String] = [:]
    var buffer: [String] = []

    func flush() {
      let text = buffer.joined(separator: "\n").trimmedForPublishing
      buffer = []
      guard !text.isEmpty else { return }
      let path = headings.keys.sorted().compactMap { headings[$0] }.joined(separator: " › ")
      sections.append(
        KnowledgeExtractedSection(
          headingPath: path.nilIfEmpty,
          text: text
        ))
    }

    for line in source.components(separatedBy: .newlines) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      let hashes = trimmed.prefix { $0 == "#" }.count
      if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
        flush()
        let heading = trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        headings[hashes] = heading
        if hashes < 6 {
          for level in (hashes + 1)...6 { headings.removeValue(forKey: level) }
        }
      } else {
        buffer.append(line)
      }
    }
    flush()
    if sections.isEmpty {
      return [KnowledgeExtractedSection(text: source)]
    }
    return sections
  }

  private func firstMarkdownHeading(_ source: String) -> String? {
    source.components(separatedBy: .newlines).compactMap { line -> String? in
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard trimmed.hasPrefix("# ") else { return nil }
      return String(trimmed.dropFirst(2)).trimmedForPublishing.nilIfEmpty
    }.first
  }

  private func listValue(_ value: String?) -> [String] {
    guard let value else { return [] }
    let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    return
      trimmed
      .components(separatedBy: CharacterSet(charactersIn: ",，"))
      .map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
          .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
      }
      .filter { !$0.isEmpty }
  }

  private func firstNonEmptyLine(_ text: String) -> String? {
    text.components(separatedBy: .newlines)
      .map { $0.trimmedForPublishing }
      .first(where: { !$0.isEmpty })?
      .nilIfEmpty
  }

  package static func humanizedFilename(_ name: String) -> String {
    let stem = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
    let humanized =
      stem
      .replacingOccurrences(of: "[-_]", with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return humanized.nilIfEmpty ?? "未命名资料"
  }

  package func humanizedFilename(_ name: String) -> String {
    Self.humanizedFilename(name)
  }
}

struct KnowledgePDFOCRExtractionFailure: LocalizedError {
  let failedPageCount: Int
  let diagnostics: [String]

  var errorDescription: String? {
    CoreL10n.format(
      "PDF OCR 处理失败，未提取到可检索文本。原始 PDF 未修改，请稍后重试。失败页数：%@；错误详情：%@",
      "\(failedPageCount)", diagnostics.joined(separator: "；")
    )
  }
}
