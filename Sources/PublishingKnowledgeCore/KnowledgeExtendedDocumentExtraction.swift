import Foundation
import PublishingCoreSupport
import zlib

/// Safe bounded ZIP-based extractors for EPUB and DOCX documents.
/// Uses in-process zlib decompression with strict zip-bomb caps and zero external tools.
package enum KnowledgeExtendedDocumentExtraction {
  private static let maxZipEntries = 256
  private static let maxZipEntryBytes = 8 * 1_024 * 1_024
  private static let maxZipTotalBytes = 32 * 1_024 * 1_024

  package static func extractEPUB(
    data: Data,
    sourceName: String,
    htmlExtractor: (Data, String) throws -> KnowledgeContentExtraction
  ) throws -> KnowledgeContentExtraction {
    let archive = try BoundedZIPArchive(data: data)
    guard let containerData = try archive.data(forEntryNamed: "META-INF/container.xml"),
      let containerXML = String(data: containerData, encoding: .utf8),
      let opfPath = firstRegexCapture(
        in: containerXML,
        pattern: #"full-path\s*=\s*["']([^"']+)["']"#
      )
    else {
      throw KnowledgeLibraryError.unreadableSource(sourceName)
    }

    guard let opfData = try archive.data(forEntryNamed: opfPath),
      let opfXML = String(data: opfData, encoding: .utf8)
    else {
      throw KnowledgeLibraryError.unreadableSource(sourceName)
    }

    let opfDirectory = (opfPath as NSString).deletingLastPathComponent
    let title =
      firstTagText(in: opfXML, tagNames: ["dc:title", "title"])
      ?? humanizedFilename(sourceName)
    let authors = allTagTexts(in: opfXML, tagNames: ["dc:creator", "creator"])
    let language = firstTagText(in: opfXML, tagNames: ["dc:language", "language"])
    let summary = firstTagText(in: opfXML, tagNames: ["dc:description", "description"]) ?? ""

    let manifest = parseOPFManifest(opfXML)
    let spineIDs = Array(parseOPFSpineIDRefs(opfXML).prefix(1_000))
    var sections: [KnowledgeExtractedSection] = []
    var warnings: [String] = []
    var totalExtractedBytes = 0

    for idRef in spineIDs {
      try Task.checkCancellation()
      guard let href = manifest[idRef] else { continue }
      let resolvedPath = opfDirectory.isEmpty ? href : opfDirectory + "/" + href
      let normalized = normalizeZipPath(resolvedPath)
      guard let chapterData = try archive.data(forEntryNamed: normalized) else { continue }
      totalExtractedBytes += chapterData.count
      guard totalExtractedBytes <= maxZipTotalBytes else {
        throw KnowledgeLibraryError.sourceLimitExceeded("压缩文档解压体积超过上限。")
      }
      do {
        let extracted = try htmlExtractor(chapterData, normalized)
        for section in extracted.sections {
          let heading = section.headingPath ?? (extracted.title.isEmpty ? nil : extracted.title)
          sections.append(KnowledgeExtractedSection(headingPath: heading, text: section.text))
        }
      } catch {
        warnings.append("跳过无法解析的章节：\(normalized)")
      }
    }

    guard !sections.isEmpty else {
      throw KnowledgeLibraryError.emptyContent(sourceName)
    }
    return KnowledgeContentExtraction(
      kind: .book,
      title: title,
      authors: authors,
      language: language,
      summary: summary,
      tags: ["epub"],
      sections: sections,
      warnings: warnings
    )
  }

  package static func extractDOCX(
    data: Data,
    sourceName: String
  ) throws -> KnowledgeContentExtraction {
    let archive = try BoundedZIPArchive(data: data)
    guard let docData = try archive.data(forEntryNamed: "word/document.xml"),
      let docXML = String(data: docData, encoding: .utf8)
    else {
      throw KnowledgeLibraryError.unreadableSource(sourceName)
    }

    var title = humanizedFilename(sourceName)
    var authors: [String] = []
    if let coreData = try archive.data(forEntryNamed: "docProps/core.xml"),
      let coreXML = String(data: coreData, encoding: .utf8)
    {
      if let coreTitle = firstTagText(in: coreXML, tagNames: ["dc:title", "title"]),
        !coreTitle.isEmpty
      {
        title = coreTitle
      }
      authors = allTagTexts(in: coreXML, tagNames: ["dc:creator", "creator"])
    }

    let sections = parseDOCXSections(docXML)
    guard !sections.isEmpty else {
      throw KnowledgeLibraryError.emptyContent(sourceName)
    }
    return KnowledgeContentExtraction(
      kind: .article,
      title: title,
      authors: authors,
      language: nil,
      summary: String(sections.first?.text.prefix(200) ?? ""),
      tags: ["docx"],
      sections: sections,
      warnings: []
    )
  }

  package static func extractRTF(
    data: Data,
    sourceName: String
  ) throws -> KnowledgeContentExtraction {
    try KnowledgeBibliographyAndRTFExtraction.extractRTF(data: data, sourceName: sourceName)
  }

  package static func extractBibTeX(
    data: Data,
    sourceName: String
  ) throws -> KnowledgeContentExtraction {
    try KnowledgeBibliographyAndRTFExtraction.extractBibTeX(data: data, sourceName: sourceName)
  }

  package static func extractRIS(
    data: Data,
    sourceName: String
  ) throws -> KnowledgeContentExtraction {
    try KnowledgeBibliographyAndRTFExtraction.extractRIS(data: data, sourceName: sourceName)
  }

  private static func parseDOCXSections(_ xml: String) -> [KnowledgeExtractedSection] {
    var sections: [KnowledgeExtractedSection] = []
    var currentHeading: String?
    var currentParagraphs: [String] = []

    func flush() {
      guard !currentParagraphs.isEmpty else { return }
      sections.append(
        KnowledgeExtractedSection(
          headingPath: currentHeading,
          text: currentParagraphs.joined(separator: "\n\n")
        )
      )
      currentParagraphs.removeAll(keepingCapacity: true)
    }

    let matches = allRegexCaptures(in: xml, pattern: #"<w:p\b[^>]*>([\s\S]*?)</w:p>"#)
    for body in matches {
      let style = firstRegexCapture(in: body, pattern: #"<w:pStyle\b[^>]*w:val="([^"]+)""#)
      let isHeading = style?.lowercased().hasPrefix("heading") == true
      let textRuns = allRegexCaptures(in: body, pattern: #"<w:t\b[^>]*>([\s\S]*?)</w:t>"#)
      let paragraphText = decodeXMLEntities(textRuns.joined())
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !paragraphText.isEmpty else { continue }
      if isHeading {
        flush()
        currentHeading = paragraphText
      } else {
        currentParagraphs.append(paragraphText)
      }
    }
    flush()
    return sections
  }

  private static func parseOPFManifest(_ opfXML: String) -> [String: String] {
    var map: [String: String] = [:]
    for attrs in allRegexCaptures(in: opfXML, pattern: #"<item\b([^>]+)/?>"#) {
      if let id = firstRegexCapture(in: attrs, pattern: #"id\s*=\s*["']([^"']+)["']"#),
        let href = firstRegexCapture(in: attrs, pattern: #"href\s*=\s*["']([^"']+)["']"#)
      {
        map[id] = href.removingPercentEncoding ?? href
      }
    }
    return map
  }

  private static func parseOPFSpineIDRefs(_ opfXML: String) -> [String] {
    allRegexCaptures(in: opfXML, pattern: #"<itemref\b[^>]*idref\s*=\s*["']([^"']+)["']"#)
  }

  private static func normalizeZipPath(_ path: String) -> String {
    var parts: [String] = []
    for segment in path.split(separator: "/") {
      if segment == "." || segment.isEmpty { continue }
      if segment == ".." {
        if !parts.isEmpty { parts.removeLast() }
      } else {
        parts.append(String(segment))
      }
    }
    return parts.joined(separator: "/")
  }

  private static func humanizedFilename(_ sourceName: String) -> String {
    let base = URL(fileURLWithPath: sourceName).deletingPathExtension().lastPathComponent
    return base.replacingOccurrences(of: "-", with: " ")
      .replacingOccurrences(of: "_", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func firstTagText(in xml: String, tagNames: [String]) -> String? {
    for tag in tagNames {
      let escaped = NSRegularExpression.escapedPattern(for: tag)
      if let raw = firstRegexCapture(
        in: xml,
        pattern: #"<\s*"# + escaped + #"\b[^>]*>([\s\S]*?)</\s*"# + escaped + #"\s*>"#
      ) {
        let cleaned = decodeXMLEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty { return cleaned }
      }
    }
    return nil
  }

  private static func allTagTexts(in xml: String, tagNames: [String]) -> [String] {
    var results: [String] = []
    for tag in tagNames {
      let escaped = NSRegularExpression.escapedPattern(for: tag)
      let captures = allRegexCaptures(
        in: xml,
        pattern: #"<\s*"# + escaped + #"\b[^>]*>([\s\S]*?)</\s*"# + escaped + #"\s*>"#
      )
      for raw in captures {
        let cleaned = decodeXMLEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty, !results.contains(cleaned) { results.append(cleaned) }
      }
    }
    return results
  }

  private static func firstRegexCapture(in text: String, pattern: String) -> String? {
    allRegexCaptures(in: text, pattern: pattern).first
  }

  private static func allRegexCaptures(in text: String, pattern: String) -> [String] {
    let regex: NSRegularExpression
    do {
      regex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    } catch {
      return []
    }
    let ns = text as NSString
    return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
      match in
      guard match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound else { return nil }
      return ns.substring(with: match.range(at: 1))
    }
  }

  private static func decodeXMLEntities(_ text: String) -> String {
    text
      .replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">")
      .replacingOccurrences(of: "&quot;", with: "\"")
      .replacingOccurrences(of: "&apos;", with: "'")
      .replacingOccurrences(of: "&#39;", with: "'")
  }

  private struct BoundedZIPArchive {
    struct Entry {
      let name: String
      let compressionMethod: UInt16
      let compressedSize: Int
      let uncompressedSize: Int
      let localHeaderOffset: Int
    }

    private let bytes: [UInt8]
    private let entries: [String: Entry]

    init(data: Data) throws {
      let bytes = [UInt8](data)
      self.bytes = bytes
      guard bytes.count >= 22 else { throw KnowledgeLibraryError.unreadableSource("zip") }

      let searchStart = max(0, bytes.count - 65_557)
      var eocdOffset: Int?
      var cursor = bytes.count - 22
      while cursor >= searchStart {
        if bytes[cursor] == 0x50, bytes[cursor + 1] == 0x4B,
          bytes[cursor + 2] == 0x05, bytes[cursor + 3] == 0x06
        {
          eocdOffset = cursor
          break
        }
        cursor -= 1
      }
      guard let eocdOffset else { throw KnowledgeLibraryError.unreadableSource("zip") }
      let entryCount = Int(Self.readUInt16(bytes, at: eocdOffset + 10))
      let centralDirSize = Int(Self.readUInt32(bytes, at: eocdOffset + 12))
      let centralDirOffset = Int(Self.readUInt32(bytes, at: eocdOffset + 16))
      guard entryCount <= KnowledgeExtendedDocumentExtraction.maxZipEntries,
        centralDirOffset >= 0,
        centralDirOffset + centralDirSize <= bytes.count
      else { throw KnowledgeLibraryError.unreadableSource("zip") }

      var parsed: [String: Entry] = [:]
      var offset = centralDirOffset
      var totalUncompressed = 0
      for _ in 0..<entryCount {
        guard offset + 46 <= bytes.count,
          bytes[offset] == 0x50, bytes[offset + 1] == 0x4B,
          bytes[offset + 2] == 0x01, bytes[offset + 3] == 0x02
        else { break }
        let method = Self.readUInt16(bytes, at: offset + 10)
        let compressed = Int(Self.readUInt32(bytes, at: offset + 20))
        let uncompressed = Int(Self.readUInt32(bytes, at: offset + 24))
        let nameLen = Int(Self.readUInt16(bytes, at: offset + 28))
        let extraLen = Int(Self.readUInt16(bytes, at: offset + 30))
        let commentLen = Int(Self.readUInt16(bytes, at: offset + 32))
        let localOffset = Int(Self.readUInt32(bytes, at: offset + 42))
        let nameStart = offset + 46
        guard nameStart + nameLen <= bytes.count else { break }
        let name = String(decoding: bytes[nameStart..<(nameStart + nameLen)], as: UTF8.self)
        offset = nameStart + nameLen + extraLen + commentLen
        guard uncompressed <= KnowledgeExtendedDocumentExtraction.maxZipEntryBytes else { continue }
        totalUncompressed += uncompressed
        guard totalUncompressed <= KnowledgeExtendedDocumentExtraction.maxZipTotalBytes else {
          throw KnowledgeLibraryError.sourceLimitExceeded("压缩文档解压体积超过上限。")
        }
        parsed[name] = Entry(
          name: name,
          compressionMethod: method,
          compressedSize: compressed,
          uncompressedSize: uncompressed,
          localHeaderOffset: localOffset
        )
      }
      self.entries = parsed
    }

    func data(forEntryNamed name: String) throws -> Data? {
      guard let entry = entries[name] else { return nil }
      let offset = entry.localHeaderOffset
      guard offset + 30 <= bytes.count,
        bytes[offset] == 0x50, bytes[offset + 1] == 0x4B,
        bytes[offset + 2] == 0x03, bytes[offset + 3] == 0x04
      else { return nil }
      let nameLen = Int(Self.readUInt16(bytes, at: offset + 26))
      let extraLen = Int(Self.readUInt16(bytes, at: offset + 28))
      let dataStart = offset + 30 + nameLen + extraLen
      let dataEnd = dataStart + entry.compressedSize
      guard dataStart >= 0, dataEnd <= bytes.count else { return nil }
      let payload = Data(bytes[dataStart..<dataEnd])
      if entry.compressionMethod == 0 {
        guard entry.compressedSize == entry.uncompressedSize,
          entry.compressedSize <= KnowledgeExtendedDocumentExtraction.maxZipEntryBytes
        else { return nil }
        return payload
      }
      if entry.compressionMethod == 8 {
        return try Self.inflateRawDeflate(
          payload,
          expectedSize: entry.uncompressedSize,
          maximumSize: KnowledgeExtendedDocumentExtraction.maxZipEntryBytes
        )
      }
      return nil
    }

    private static func inflateRawDeflate(
      _ compressed: Data,
      expectedSize: Int,
      maximumSize: Int
    ) throws -> Data {
      guard !compressed.isEmpty else { return Data() }
      var stream = z_stream()
      let initStatus = inflateInit2_(
        &stream,
        -MAX_WBITS,
        ZLIB_VERSION,
        Int32(MemoryLayout<z_stream>.size)
      )
      guard initStatus == Z_OK else { throw KnowledgeLibraryError.unreadableSource("zlib") }
      defer { inflateEnd(&stream) }

      var output = Data()
      output.reserveCapacity(min(max(expectedSize, 1024), maximumSize))
      let chunkSize = 16_384
      var chunk = [UInt8](repeating: 0, count: chunkSize)

      let status: Int32 = compressed.withUnsafeBytes { rawInput in
        guard let base = rawInput.bindMemory(to: Bytef.self).baseAddress else {
          return Z_DATA_ERROR
        }
        stream.next_in = UnsafeMutablePointer(mutating: base)
        stream.avail_in = uInt(compressed.count)

        while true {
          let stepStatus: Int32 = chunk.withUnsafeMutableBytes { rawOut in
            guard let outBase = rawOut.bindMemory(to: Bytef.self).baseAddress else {
              return Z_MEM_ERROR
            }
            stream.next_out = outBase
            stream.avail_out = uInt(chunkSize)
            return inflate(&stream, Z_NO_FLUSH)
          }
          let produced = chunkSize - Int(stream.avail_out)
          if produced > 0 {
            if output.count + produced > maximumSize { return Z_BUF_ERROR }
            output.append(chunk, count: produced)
          }
          if stepStatus == Z_STREAM_END { return Z_OK }
          if stepStatus != Z_OK { return stepStatus }
        }
      }
      guard status == Z_OK else { throw KnowledgeLibraryError.unreadableSource("zlib") }
      return output
    }

    private static func readUInt16(_ bytes: [UInt8], at index: Int) -> UInt16 {
      UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], at index: Int) -> UInt32 {
      UInt32(bytes[index])
        | (UInt32(bytes[index + 1]) << 8)
        | (UInt32(bytes[index + 2]) << 16)
        | (UInt32(bytes[index + 3]) << 24)
    }
  }
}
