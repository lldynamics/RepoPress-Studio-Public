import Foundation
import PublishingCoreSupport

/// Pure-Swift extractors for RTF, BibTeX (`.bib`), and RIS (`.ris`) documents.
package enum KnowledgeBibliographyAndRTFExtraction {
  package static func extractRTF(
    data: Data,
    sourceName: String
  ) throws -> KnowledgeContentExtraction {
    let raw = String(decoding: data, as: UTF8.self)
    guard raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{\\rtf") else {
      throw KnowledgeLibraryError.unreadableSource(sourceName)
    }
    let plainText = parseRTFPlainText(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !plainText.isEmpty else {
      throw KnowledgeLibraryError.emptyContent(sourceName)
    }
    let paragraphs = plainText.components(separatedBy: "\n\n")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let sections = paragraphs.map { KnowledgeExtractedSection(text: $0) }
    return KnowledgeContentExtraction(
      kind: .text,
      title: humanizedFilename(sourceName),
      authors: [],
      language: nil,
      summary: String(plainText.prefix(200)),
      tags: ["rtf"],
      sections: sections,
      warnings: []
    )
  }

  package static func extractBibTeX(
    data: Data,
    sourceName: String
  ) throws -> KnowledgeContentExtraction {
    guard let text = String(data: data, encoding: .utf8) else {
      throw KnowledgeLibraryError.unreadableSource(sourceName)
    }
    let entries = parseBibTeXEntries(text)
    guard !entries.isEmpty else {
      throw KnowledgeLibraryError.emptyContent(sourceName)
    }
    return buildBibliographyExtraction(
      entries: entries, sourceName: sourceName, formatTag: "bibtex")
  }

  package static func extractRIS(
    data: Data,
    sourceName: String
  ) throws -> KnowledgeContentExtraction {
    guard let text = String(data: data, encoding: .utf8) else {
      throw KnowledgeLibraryError.unreadableSource(sourceName)
    }
    let entries = try parseRISEntries(text)
    guard !entries.isEmpty else {
      throw KnowledgeLibraryError.emptyContent(sourceName)
    }
    return buildBibliographyExtraction(entries: entries, sourceName: sourceName, formatTag: "ris")
  }

  private struct BibliographyEntry {
    var citationKey: String
    var entryType: String
    var title: String
    var authors: [String]
    var year: String?
    var venue: String?
    var doi: String?
    var url: String?
    var abstractText: String?
    var keywords: [String]
  }

  private static func buildBibliographyExtraction(
    entries: [BibliographyEntry],
    sourceName: String,
    formatTag: String
  ) -> KnowledgeContentExtraction {
    let single = entries.count == 1 ? entries[0] : nil
    let title = single?.title ?? humanizedFilename(sourceName)
    let authors = single?.authors ?? Array(Set(entries.flatMap(\.authors))).sorted()
    var tags = Set([formatTag])
    for entry in entries {
      if let year = entry.year, !year.isEmpty { tags.insert(year) }
      for keyword in entry.keywords.prefix(8) { tags.insert(keyword) }
    }

    let sections = entries.map { entry -> KnowledgeExtractedSection in
      var lines: [String] = []
      if !entry.authors.isEmpty {
        lines.append("Authors: " + entry.authors.joined(separator: "; "))
      }
      if let year = entry.year, !year.isEmpty { lines.append("Year: \(year)") }
      if let venue = entry.venue, !venue.isEmpty { lines.append("Venue: \(venue)") }
      if let doi = entry.doi, !doi.isEmpty { lines.append("DOI: https://doi.org/\(doi)") }
      if let url = entry.url, !url.isEmpty { lines.append("URL: \(url)") }
      if let abstractText = entry.abstractText, !abstractText.isEmpty {
        lines.append("")
        lines.append(abstractText)
      }
      let heading =
        entry.citationKey.isEmpty ? entry.title : "\(entry.title) [@\(entry.citationKey)]"
      return KnowledgeExtractedSection(
        headingPath: heading,
        text: lines.isEmpty ? entry.title : lines.joined(separator: "\n")
      )
    }

    let summary =
      single?.abstractText?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
      ?? "\(entries.count) 篇文献条目"
    return KnowledgeContentExtraction(
      kind: .article,
      title: title,
      authors: authors,
      language: nil,
      summary: String(summary.prefix(300)),
      tags: Array(tags).sorted(),
      sections: sections,
      warnings: []
    )
  }

  private static func parseBibTeXEntries(_ text: String) -> [BibliographyEntry] {
    var entries: [BibliographyEntry] = []
    var cursor = text.startIndex
    while let atIndex = text[cursor...].firstIndex(of: "@") {
      let afterAt = text.index(after: atIndex)
      guard let braceStart = text[afterAt...].firstIndex(of: "{") else { break }
      let entryType = text[afterAt..<braceStart].trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
      var depth = 0
      var scan = braceStart
      var braceEnd: String.Index?
      while scan < text.endIndex {
        let ch = text[scan]
        if ch == "{" { depth += 1 }
        if ch == "}" {
          depth -= 1
          if depth == 0 {
            braceEnd = scan
            break
          }
        }
        scan = text.index(after: scan)
      }
      guard let braceEnd else { break }
      cursor = text.index(after: braceEnd)
      if entryType == "comment" || entryType == "preamble" || entryType == "string" { continue }

      let body = String(text[text.index(after: braceStart)..<braceEnd])
      guard let firstComma = body.firstIndex(of: ",") else { continue }
      let key = body[..<firstComma].trimmingCharacters(in: .whitespacesAndNewlines)
      let fieldsText = String(body[body.index(after: firstComma)...])
      let fields = parseBibTeXFields(fieldsText)
      let title = cleanBibTeXValue(fields["title"] ?? key)
      guard !title.isEmpty else { continue }
      let authors =
        (fields["author"] ?? "")
        .components(separatedBy: " and ")
        .map { cleanBibTeXValue($0) }
        .filter { !$0.isEmpty }
      let keywords =
        (fields["keywords"] ?? "")
        .split(whereSeparator: { $0 == "," || $0 == ";" })
        .map { cleanBibTeXValue(String($0)) }
        .filter { !$0.isEmpty }
      entries.append(
        BibliographyEntry(
          citationKey: key,
          entryType: entryType,
          title: title,
          authors: authors,
          year: fields["year"].map(cleanBibTeXValue),
          venue: (fields["journal"] ?? fields["booktitle"] ?? fields["publisher"])
            .map(cleanBibTeXValue),
          doi: fields["doi"].map(cleanBibTeXValue),
          url: fields["url"].map(cleanBibTeXValue),
          abstractText: fields["abstract"].map(cleanBibTeXValue),
          keywords: keywords
        )
      )
    }
    return entries
  }

  private static func parseBibTeXFields(_ text: String) -> [String: String] {
    var fields: [String: String] = [:]
    var idx = text.startIndex
    while idx < text.endIndex {
      while idx < text.endIndex, text[idx].isWhitespace || text[idx] == "," {
        idx = text.index(after: idx)
      }
      let keyStart = idx
      while idx < text.endIndex, text[idx] != "=", text[idx] != "\n" {
        idx = text.index(after: idx)
      }
      guard idx < text.endIndex, text[idx] == "=" else { break }
      let key = text[keyStart..<idx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      idx = text.index(after: idx)
      while idx < text.endIndex, text[idx].isWhitespace { idx = text.index(after: idx) }
      guard idx < text.endIndex else { break }

      let value: String
      if text[idx] == "{" {
        var depth = 0
        let valStart = text.index(after: idx)
        while idx < text.endIndex {
          if text[idx] == "{" { depth += 1 }
          if text[idx] == "}" {
            depth -= 1
            if depth == 0 { break }
          }
          idx = text.index(after: idx)
        }
        value = String(text[valStart..<idx])
        if idx < text.endIndex { idx = text.index(after: idx) }
      } else if text[idx] == "\"" {
        let valStart = text.index(after: idx)
        idx = valStart
        while idx < text.endIndex, text[idx] != "\"" {
          idx = text.index(after: idx)
        }
        value = String(text[valStart..<idx])
        if idx < text.endIndex { idx = text.index(after: idx) }
      } else {
        let valStart = idx
        while idx < text.endIndex, text[idx] != ",", text[idx] != "\n" {
          idx = text.index(after: idx)
        }
        value = String(text[valStart..<idx])
      }
      if !key.isEmpty { fields[key] = value }
    }
    return fields
  }

  private static func cleanBibTeXValue(_ raw: String) -> String {
    raw
      .replacingOccurrences(of: "{", with: "")
      .replacingOccurrences(of: "}", with: "")
      .split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func parseRISEntries(_ text: String) throws -> [BibliographyEntry] {
    var entries: [BibliographyEntry] = []
    var currentTitle = ""
    var currentAuthors: [String] = []
    var currentYear: String?
    var currentVenue: String?
    var currentDOI: String?
    var currentURL: String?
    var currentAbstractLines: [String] = []
    var currentKeywords: [String] = []
    var currentType = "article"
    var hasFields = false

    func flush() {
      guard hasFields, !currentTitle.isEmpty else { return }
      entries.append(
        BibliographyEntry(
          citationKey: "",
          entryType: currentType,
          title: currentTitle,
          authors: currentAuthors,
          year: currentYear,
          venue: currentVenue,
          doi: currentDOI,
          url: currentURL,
          abstractText: currentAbstractLines.isEmpty ? nil : currentAbstractLines.joined(separator: "\n"),
          keywords: currentKeywords
        )
      )
      currentTitle = ""
      currentAuthors = []
      currentYear = nil
      currentVenue = nil
      currentDOI = nil
      currentURL = nil
      currentAbstractLines.removeAll(keepingCapacity: true)
      currentKeywords = []
      currentType = "article"
      hasFields = false
    }

    for line in text.components(separatedBy: .newlines) {
      try Task.checkCancellation()
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard trimmed.count >= 6 else { continue }
      let tag = String(trimmed.prefix(2))
      let separator = String(trimmed.dropFirst(2).prefix(4))
      guard separator == "  - " || trimmed.hasPrefix("\(tag)  -") else { continue }
      let value = trimmed.dropFirst(min(trimmed.count, 6))
        .trimmingCharacters(in: .whitespacesAndNewlines)
      switch tag {
      case "TY":
        flush()
        currentType = value.lowercased()
        hasFields = true
      case "ER":
        flush()
      case "TI", "T1":
        if currentTitle.isEmpty { currentTitle = value }
        hasFields = true
      case "AU", "A1":
        if !value.isEmpty { currentAuthors.append(value) }
        hasFields = true
      case "PY", "Y1":
        currentYear = String(value.prefix(4))
      case "JO", "JF", "T2":
        if currentVenue == nil { currentVenue = value }
      case "DO":
        currentDOI = value
      case "UR":
        currentURL = value
      case "AB", "N2":
        currentAbstractLines.append(value)
      case "KW":
        if !value.isEmpty { currentKeywords.append(value) }
      default:
        break
      }
    }
    flush()
    return entries
  }

  private static func parseRTFPlainText(_ rtf: String) -> String {
    let skipDestinations: Set<String> = [
      "fonttbl", "colortbl", "stylesheet", "info", "pict", "object", "header", "footer",
      "listtable", "listoverridetable", "revtbl", "rsidtbl", "generator", "xmlnstbl",
    ]
    var output = ""
    var stack: [Bool] = []
    var skipping = false
    var index = rtf.startIndex

    while index < rtf.endIndex {
      let ch = rtf[index]
      if ch == "{" {
        stack.append(skipping)
        index = rtf.index(after: index)
        continue
      }
      if ch == "}" {
        skipping = stack.popLast() ?? false
        index = rtf.index(after: index)
        continue
      }
      if ch == "\\" {
        index = rtf.index(after: index)
        guard index < rtf.endIndex else { break }
        let next = rtf[index]
        if next == "*" {
          skipping = true
          index = rtf.index(after: index)
          continue
        }
        if next == "\\" || next == "{" || next == "}" {
          if !skipping { output.append(next) }
          index = rtf.index(after: index)
          continue
        }
        if next == "'" {
          let hexStart = rtf.index(after: index)
          if let hexEnd = rtf.index(hexStart, offsetBy: 2, limitedBy: rtf.endIndex),
            let byte = UInt8(rtf[hexStart..<hexEnd], radix: 16)
          {
            if !skipping, let scalar = UnicodeScalar(Int(byte)) {
              output.unicodeScalars.append(scalar)
            }
            index = hexEnd
            continue
          }
        }
        var word = ""
        while index < rtf.endIndex, rtf[index].isASCII, rtf[index].isLetter {
          word.append(rtf[index])
          index = rtf.index(after: index)
        }
        var param = ""
        if index < rtf.endIndex, rtf[index] == "-" || rtf[index].isNumber {
          param.append(rtf[index])
          index = rtf.index(after: index)
          while index < rtf.endIndex, rtf[index].isNumber {
            param.append(rtf[index])
            index = rtf.index(after: index)
          }
        }
        if index < rtf.endIndex, rtf[index] == " " {
          index = rtf.index(after: index)
        }
        if skipDestinations.contains(word) {
          skipping = true
        } else if !skipping {
          switch word {
          case "par", "line": output.append("\n\n")
          case "tab": output.append("\t")
          case "u":
            if let rawCode = Int(param) {
              let code = rawCode < 0 ? rawCode + 65_536 : rawCode
              if let scalar = UnicodeScalar(code) {
                output.unicodeScalars.append(scalar)
              }
              if index < rtf.endIndex, rtf[index] != "\\", rtf[index] != "{", rtf[index] != "}" {
                index = rtf.index(after: index)
              }
            }
          default:
            break
          }
        }
        continue
      }
      if ch != "\r", ch != "\n", !skipping {
        output.append(ch)
      }
      index = rtf.index(after: index)
    }
    return output
  }

  private static func humanizedFilename(_ sourceName: String) -> String {
    let base = URL(fileURLWithPath: sourceName).deletingPathExtension().lastPathComponent
    return base.replacingOccurrences(of: "-", with: " ")
      .replacingOccurrences(of: "_", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
