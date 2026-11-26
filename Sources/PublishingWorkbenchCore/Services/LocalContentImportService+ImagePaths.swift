import Foundation

extension LocalContentImportService {
  func markdownImagePath(_ rawValue: String) -> String? {
    var value = rawValue.trimmedForPublishing
    if value.hasPrefix("<"), let closingIndex = value.firstIndex(of: ">") {
      value = String(value[value.index(after: value.startIndex)..<closingIndex])
    } else if let firstToken = value.split(whereSeparator: \.isWhitespace).first {
      value = String(firstToken)
    }

    value = value.trimmedForPublishing
    guard !value.isEmpty,
      !value.hasPrefix("http://"),
      !value.hasPrefix("https://"),
      !value.hasPrefix("data:")
    else {
      return nil
    }
    return value
  }

}
