import Foundation

package enum MarkdownSourceEquality {
  /// Exact spelling matters for editor revisions and UTF-16 ranges. Compare
  /// shared storage by identity, and independent buffers in one bulk operation.
  package static func matches(_ lhs: String, _ rhs: String) -> Bool {
    if !lhs.isContiguousUTF8 || !rhs.isContiguousUTF8 {
      // A string backed by AppKit can share the buffer already staged by
      // the editor. Forcing UTF-8 storage would transcode both full copies.
      let left = lhs as NSString
      let right = rhs as NSString
      return left === right
        || (left.length == right.length && left.compare(rhs, options: .literal) == .orderedSame)
    }
    guard lhs.utf8.count == rhs.utf8.count else { return false }
    var left = lhs
    var right = rhs
    return left.withUTF8 { a in
      right.withUTF8 { b in
        guard let first = a.baseAddress, let second = b.baseAddress else { return a.isEmpty }
        return first == second || memcmp(first, second, a.count) == 0
      }
    }
  }
}
