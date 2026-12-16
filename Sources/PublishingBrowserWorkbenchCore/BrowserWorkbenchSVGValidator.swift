import Foundation
import PublishingDomainContracts

public enum BrowserWorkbenchSVGValidator {
  private static let maxSVGBytes = 6 * 1024 * 1024
  private static let maxElementDepth = 64
  private static let maxElementCount = 10_000
  private static let maxUseElementCount = 32

  private static let allowedNamespaces: Set<String> = [
    "",
    "http://www.w3.org/2000/svg",
    "http://www.w3.org/1999/xlink",
    "http://www.w3.org/XML/1998/namespace",
  ]

  private static let allowedElements: Set<String> = [
    "svg", "g", "defs", "symbol", "use", "title", "desc", "metadata",
    "path", "rect", "circle", "ellipse", "line", "polyline", "polygon",
    "text", "tspan", "textpath",
    "lineargradient", "radialgradient", "stop",
    "clippath", "mask", "pattern", "marker", "switch",
    "filter", "fegaussianblur", "feoffset", "femerge", "femergenode",
    "feblend", "fecolormatrix", "fecomponenttransfer",
    "fefuncr", "fefuncg", "fefuncb", "fefunca",
    "fecomposite", "feflood", "fedropshadow",
  ]

  private static let allowedAttributeNames: Set<String> = [
    "id", "class", "lang", "space", "viewbox", "width", "height", "version",
    "preserveaspectratio", "color", "fill", "fill-rule", "fill-opacity",
    "stroke", "stroke-width", "stroke-linecap", "stroke-linejoin",
    "stroke-dasharray", "stroke-dashoffset", "stroke-miterlimit", "stroke-opacity",
    "opacity", "visibility", "display", "overflow", "transform",
    "d", "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry",
    "fx", "fy", "fr", "points", "pathlength",
    "offset", "stop-color", "stop-opacity", "gradientunits", "gradienttransform", "spreadmethod",
    "clip-path", "clip-rule", "clippathunits",
    "mask", "maskunits", "maskcontentunits",
    "patternunits", "patterncontentunits", "patterntransform",
    "markerwidth", "markerheight", "markerunits", "refx", "refy", "orient",
    "marker-start", "marker-mid", "marker-end",
    "font-family", "font-size", "font-weight", "font-style", "letter-spacing",
    "word-spacing", "text-anchor", "text-decoration", "dominant-baseline",
    "alignment-baseline", "dx", "dy", "rotate", "startoffset", "textlength",
    "lengthadjust", "href", "role", "focusable", "tabindex",
    "filter", "filterunits", "primitiveunits", "in", "in2", "result", "stddeviation",
    "mode", "type", "values", "operator", "k1", "k2", "k3", "k4",
    "flood-color", "flood-opacity", "slope", "intercept", "amplitude", "exponent",
    "tablevalues", "edge-mode", "edgemode", "color-interpolation-filters",
    "shape-rendering", "text-rendering", "vector-effect", "paint-order",
  ]

  private static let forbiddenPrologPatterns: [String] = [
    #"(?i)<!\s*(?:doctype|entity)\b"#,
    #"(?i)<\?\s*xml-stylesheet\b"#,
  ]

  public static func isSafeStaticSVG(_ data: Data) -> Bool {
    guard !data.isEmpty, data.count <= maxSVGBytes,
      let text = String(data: data, encoding: .utf8),
      !text.unicodeScalars.contains(where: {
        ($0.value <= 0x08) || $0.value == 0x0B || $0.value == 0x0C
          || ($0.value >= 0x0E && $0.value <= 0x1F)
      }),
      !forbiddenPrologPatterns.contains(where: {
        text.range(of: $0, options: .regularExpression) != nil
      })
    else { return false }

    let parser = XMLParser(data: data)
    let delegate = ParserDelegate()
    parser.shouldProcessNamespaces = true
    parser.shouldReportNamespacePrefixes = false
    parser.shouldResolveExternalEntities = false
    parser.delegate = delegate
    return parser.parse() && delegate.isSafe && delegate.sawRootSVG
      && delegate.hasBoundedUseReferences
  }

  public static func validateStaticSVG(_ data: Data) throws -> Data {
    guard isSafeStaticSVG(data) else {
      throw BrowserWorkbenchFailure(status: 400, message: "仅支持静态安全的 SVG 图片。")
    }
    return data
  }

  private static func isLocalFragmentReference(_ value: String) -> Bool {
    value.range(of: #"^#[A-Za-z_][A-Za-z0-9_.:-]*$"#, options: .regularExpression) != nil
  }

  private static func isSafeAttributeValue(_ value: String) -> Bool {
    if value.contains("\\") || value.contains("/*") {
      return false
    }
    let compact = value.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
    let normalized = String(String.UnicodeScalarView(compact)).lowercased()
    if normalized.contains("javascript:") || normalized.contains("vbscript:")
      || normalized.contains("data:") || normalized.contains("expression(")
    {
      return false
    }
    let trimChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'"))
    for match in value.matches(of: #/(?i)url\s*\(([^)]*)\)/#) {
      let inner = String(match.output.1).trimmingCharacters(in: trimChars)
      guard isLocalFragmentReference(inner) else { return false }
    }
    return true
  }

  private final class ParserDelegate: NSObject, XMLParserDelegate {
    var isSafe = true
    var sawRootSVG = false
    private var depth = 0
    private var elementCount = 0
    private var useCount = 0
    private var openIDs: [String?] = []
    private var allIDs = Set<String>()
    private var idsContainingUse = Set<String>()
    private var useTargets = Set<String>()

    var hasBoundedUseReferences: Bool {
      useTargets.isDisjoint(with: idsContainingUse)
    }

    private func reject(_ parser: XMLParser) {
      isSafe = false
      parser.abortParsing()
    }

    func parser(
      _ parser: XMLParser,
      didStartElement elementName: String,
      namespaceURI: String?,
      qualifiedName _: String?,
      attributes attributeDict: [String: String] = [:]
    ) {
      let local = elementName.lowercased()
      let uri = namespaceURI ?? ""
      if !sawRootSVG {
        guard local == "svg" else {
          reject(parser)
          return
        }
        sawRootSVG = true
      }
      depth += 1
      elementCount += 1
      guard depth <= BrowserWorkbenchSVGValidator.maxElementDepth,
        elementCount <= BrowserWorkbenchSVGValidator.maxElementCount,
        BrowserWorkbenchSVGValidator.allowedNamespaces.contains(uri),
        BrowserWorkbenchSVGValidator.allowedElements.contains(local)
      else {
        reject(parser)
        return
      }
      let id = attributeDict["id"] ?? attributeDict["xml:id"]
      if let id, !allIDs.insert(id).inserted {
        reject(parser)
        return
      }
      openIDs.append(id)
      if local == "use" {
        useCount += 1
        guard useCount <= BrowserWorkbenchSVGValidator.maxUseElementCount else {
          reject(parser)
          return
        }
        idsContainingUse.formUnion(openIDs.compactMap { $0 })
      }
      for (rawKey, rawValue) in attributeDict {
        let localKey: String
        if let colon = rawKey.lastIndex(of: ":") {
          localKey = String(rawKey[rawKey.index(after: colon)...]).lowercased()
        } else {
          localKey = rawKey.lowercased()
        }
        let isAllowedAttribute =
          !localKey.hasPrefix("on")
          && (BrowserWorkbenchSVGValidator.allowedAttributeNames.contains(localKey)
            || localKey.hasPrefix("aria-"))
        guard isAllowedAttribute else {
          reject(parser)
          return
        }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if localKey == "href" {
          guard BrowserWorkbenchSVGValidator.isLocalFragmentReference(trimmed) else {
            reject(parser)
            return
          }
          if local == "use" { useTargets.insert(String(trimmed.dropFirst())) }
        } else if !BrowserWorkbenchSVGValidator.isSafeAttributeValue(trimmed) {
          reject(parser)
          return
        }
      }
    }

    func parser(
      _ _: XMLParser,
      didEndElement _: String,
      namespaceURI _: String?,
      qualifiedName _: String?
    ) {
      depth = max(0, depth - 1)
      _ = openIDs.popLast()
    }

    func parser(
      _ parser: XMLParser,
      foundProcessingInstructionWithTarget _: String,
      data _: String?
    ) {
      reject(parser)
    }

    func parser(_ parser: XMLParser, parseErrorOccurred _: Error) {
      isSafe = false
    }
  }
}
