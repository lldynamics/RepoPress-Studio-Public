import Foundation

/// Accepts a deliberately small, static SVG subset. It is not a general SVG sanitizer.
/// Rejected documents are not rewritten or executed; callers may keep their remote placeholder.
package enum RSSStaticSVGPolicy {
  package static func accepts(_ data: Data) -> Bool {
    guard !data.isEmpty, data.count <= RSSArticleMediaCacheService.maximumImageByteCount,
      let text = String(data: data, encoding: .utf8), !text.contains("\0")
    else { return false }
    let lower = text.lowercased()
    // Reject declarations before invoking the XML parser, including internal entity expansion.
    guard !lower.contains("<!doctype"), !lower.contains("<!entity") else { return false }
    let delegate = StaticSVGDelegate()
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    parser.delegate = delegate
    return parser.parse() && delegate.valid && delegate.seenRoot && !delegate.hasChainedUse
  }
}

private final class StaticSVGDelegate: NSObject, XMLParserDelegate {
  private static let maximumUseElementCount = 32

  var valid = true
  var seenRoot = false
  private var depth = 0
  private var count = 0
  private var useCount = 0
  private var useDepth = 0
  private var idStack: [String?] = []
  private var elementNamesByID: [String: String] = [:]
  private var idsContainingUse: Set<String> = []
  private var useTargets: [String] = []

  var hasChainedUse: Bool {
    useTargets.contains { targetID in
      idsContainingUse.contains(targetID) || elementNamesByID[targetID] == "use"
    }
  }
  private let elements: Set<String> = [
    "svg", "g", "defs", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon",
    "text", "tspan", "title", "desc", "linearGradient", "radialGradient", "stop", "clipPath",
    "mask", "pattern", "symbol", "use",
  ]
  private let attributes: Set<String> = [
    "id", "viewBox", "preserveAspectRatio", "version", "x", "y", "x1", "y1", "x2", "y2",
    "width", "height", "cx", "cy", "r", "rx", "ry", "fx", "fy", "d", "points", "transform",
    "fill", "fill-opacity", "fill-rule", "stroke", "stroke-width", "stroke-opacity",
    "stroke-linecap", "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray",
    "stroke-dashoffset",
    "opacity", "clip-path", "clip-rule", "clipPathUnits", "mask", "maskUnits", "maskContentUnits",
    "gradientUnits", "gradientTransform", "spreadMethod", "offset", "stop-color", "stop-opacity",
    "patternUnits", "patternContentUnits", "patternTransform", "pathLength", "dx", "dy",
    "font-family", "font-size", "font-weight", "font-style", "text-anchor", "dominant-baseline",
    "letter-spacing", "word-spacing", "textLength", "lengthAdjust", "vector-effect", "display",
    "visibility", "color", "overflow", "role", "aria-label", "aria-hidden", "focusable",
  ]

  func parser(
    _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
    qualifiedName: String?, attributes values: [String: String]
  ) {
    depth += 1
    count += 1
    guard depth <= 128, count <= 100_000, elements.contains(name),
      seenRoot || name == "svg"
    else {
      reject(parser)
      return
    }
    let elementID = values["id"]
    if let elementID {
      elementNamesByID[elementID] = name
    }
    idStack.append(elementID)
    if name == "use" {
      useCount += 1
      useDepth += 1
      guard useDepth == 1, useCount <= Self.maximumUseElementCount else {
        reject(parser)
        return
      }
      for ancestorID in idStack.compactMap({ $0 }) {
        idsContainingUse.insert(ancestorID)
      }
    }
    seenRoot = true
    for (key, value) in values {
      if key == "xmlns", value == "http://www.w3.org/2000/svg" { continue }
      if key == "xmlns:xlink", value == "http://www.w3.org/1999/xlink" { continue }
      if key == "xml:space", ["default", "preserve"].contains(value) { continue }
      if key == "href" || key == "xlink:href" {
        guard fragment(value) else {
          reject(parser)
          return
        }
        if name == "use" {
          useTargets.append(String(value.dropFirst()))
        }
        continue
      }
      guard attributes.contains(key), safeValue(value) else {
        reject(parser)
        return
      }
    }
  }

  func parser(
    _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
  ) {
    depth -= 1
    if name == "use" {
      useDepth -= 1
    }
    if !idStack.isEmpty {
      idStack.removeLast()
    }
  }

  func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget: String, data: String?) {
    reject(parser)
  }

  private func fragment(_ value: String) -> Bool {
    guard value.hasPrefix("#"), value.count > 1 else { return false }
    return value.dropFirst().allSatisfy {
      $0.isASCII && ($0.isLetter || $0.isNumber || "_-.:".contains($0))
    }
  }

  private func safeValue(_ value: String) -> Bool {
    // No CSS escapes, directives, declarations, or arbitrary URL schemes. The only paint-server
    // reference accepted is a local fragment, after XML character references have been decoded.
    guard !value.contains("\\"), !value.contains("@"), !value.contains(":"),
      !value.contains(";"), !value.contains("<"), !value.contains(">")
    else { return false }
    let lower = value.lowercased()
    if lower.contains("url") {
      guard lower.hasPrefix("url(#"), lower.hasSuffix(")") else { return false }
      return fragment(String(value.dropFirst(4).dropLast()))
    }
    return true
  }

  private func reject(_ parser: XMLParser) {
    valid = false
    parser.abortParsing()
  }
}
