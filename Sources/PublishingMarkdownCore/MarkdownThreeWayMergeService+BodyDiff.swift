import Foundation

extension MarkdownThreeWayMergeService {
  func lineEdits(from base: [MergeLine], to side: [MergeLine]) -> [LineEdit]? {
    guard base.count <= Self.maximumLineCount,
      side.count <= Self.maximumLineCount
    else { return nil }

    var prefixCount = 0
    while prefixCount < base.count, prefixCount < side.count,
      base[prefixCount] == side[prefixCount]
    {
      prefixCount += 1
    }
    if prefixCount == base.count && prefixCount == side.count {
      return []
    }
    var baseEnd = base.count
    var sideEnd = side.count
    while baseEnd > prefixCount, sideEnd > prefixCount, base[baseEnd - 1] == side[sideEnd - 1] {
      baseEnd -= 1
      sideEnd -= 1
    }

    let midBaseCount = baseEnd - prefixCount
    let midSideCount = sideEnd - prefixCount
    if midBaseCount == 0 || midSideCount == 0 {
      return [
        LineEdit(
          range: prefixCount..<baseEnd,
          replacement: Array(side[prefixCount..<sideEnd])
        )
      ]
    }

    let rowCount = midBaseCount + 1
    let columnCount = midSideCount + 1
    let cellCount = rowCount * columnCount
    var table = Array(repeating: UInt16(0), count: cellCount)
    func offset(_ row: Int, _ column: Int) -> Int { row * columnCount + column }
    for row in stride(from: midBaseCount - 1, through: 0, by: -1) {
      for column in stride(from: midSideCount - 1, through: 0, by: -1) {
        if base[prefixCount + row] == side[prefixCount + column] {
          table[offset(row, column)] = table[offset(row + 1, column + 1)] + 1
        } else {
          table[offset(row, column)] = max(
            table[offset(row + 1, column)], table[offset(row, column + 1)])
        }
      }
    }

    var edits: [LineEdit] = []
    var baseIndex = 0
    var sideIndex = 0
    var editStart: Int?
    var replacement: [MergeLine] = []
    func flush() {
      guard let editStart else { return }
      edits.append(
        LineEdit(
          range: (prefixCount + editStart)..<(prefixCount + baseIndex),
          replacement: replacement
        )
      )
      replacement = []
    }

    while baseIndex < midBaseCount || sideIndex < midSideCount {
      if baseIndex < midBaseCount, sideIndex < midSideCount,
        base[prefixCount + baseIndex] == side[prefixCount + sideIndex]
      {
        if editStart != nil {
          flush()
          editStart = nil
        }
        baseIndex += 1
        sideIndex += 1
      } else if sideIndex < midSideCount,
        baseIndex == midBaseCount
          || table[offset(baseIndex, sideIndex + 1)] >= table[offset(baseIndex + 1, sideIndex)]
      {
        if editStart == nil { editStart = baseIndex }
        replacement.append(side[prefixCount + sideIndex])
        sideIndex += 1
      } else {
        if editStart == nil { editStart = baseIndex }
        baseIndex += 1
      }
    }
    if editStart != nil { flush() }
    return edits
  }

  func makeBodyPlan(
    base: [MergeLine],
    localEdits: [LineEdit],
    remoteEdits: [LineEdit],
    lineEnding: String
  ) -> BodyPlan {
    let changes =
      localEdits.map { TaggedEdit(side: .local, edit: $0) }
      + remoteEdits.map { TaggedEdit(side: .remote, edit: $0) }
    guard !changes.isEmpty else {
      return BodyPlan(base: base, segments: [], conflicts: [], autoMergedCount: 0)
    }

    var parent = Array(0..<changes.count)
    func root(_ value: Int) -> Int {
      var current = value
      while parent[current] != current {
        parent[current] = parent[parent[current]]
        current = parent[current]
      }
      return current
    }
    func join(_ left: Int, _ right: Int) {
      let leftRoot = root(left)
      let rightRoot = root(right)
      if leftRoot != rightRoot { parent[rightRoot] = leftRoot }
    }
    let remoteBaseIndex = localEdits.count
    var remoteStart = 0
    for localIndex in localEdits.indices {
      let localRange = localEdits[localIndex].range
      while remoteStart < remoteEdits.count,
        remoteEdits[remoteStart].range.upperBound < localRange.lowerBound
      {
        remoteStart += 1
      }
      var remoteIndex = remoteStart
      while remoteIndex < remoteEdits.count,
        remoteEdits[remoteIndex].range.lowerBound <= localRange.upperBound
      {
        if editsIntersect(localRange, remoteEdits[remoteIndex].range) {
          join(localIndex, remoteBaseIndex + remoteIndex)
        }
        remoteIndex += 1
      }
    }

    var groups: [Int: [TaggedEdit]] = [:]
    for index in changes.indices {
      groups[root(index), default: []].append(changes[index])
    }
    let sortedGroups = groups.values.sorted {
      groupRange($0).lowerBound < groupRange($1).lowerBound
    }

    var segments: [BodySegment] = []
    var conflicts: [BodyConflict] = []
    var automatic = 0
    for group in sortedGroups {
      let range = groupRange(group)
      let local = group.filter { $0.side == .local }.map(\.edit)
      let remote = group.filter { $0.side == .remote }.map(\.edit)
      if local.isEmpty {
        segments.append(
          BodySegment(
            range: range,
            content: .fixed(
              applying(localEdits: remote, to: Array(base[range]), rangeStart: range.lowerBound))))
        automatic += 1
      } else if remote.isEmpty {
        segments.append(
          BodySegment(
            range: range,
            content: .fixed(
              applying(localEdits: local, to: Array(base[range]), rangeStart: range.lowerBound))))
        automatic += 1
      } else {
        let localVersion = applying(
          localEdits: local, to: Array(base[range]), rangeStart: range.lowerBound)
        let remoteVersion = applying(
          localEdits: remote, to: Array(base[range]), rangeStart: range.lowerBound)
        if localVersion == remoteVersion {
          segments.append(BodySegment(range: range, content: .fixed(localVersion)))
          automatic += 1
        } else {
          let conflict = BodyConflict(
            id: conflicts.count,
            range: range,
            base: Array(base[range]),
            local: localVersion,
            remote: remoteVersion,
            lineEnding: lineEnding
          )
          conflicts.append(conflict)
          segments.append(BodySegment(range: range, content: .conflict(conflict)))
        }
      }
    }
    return BodyPlan(
      base: base, segments: segments, conflicts: conflicts, autoMergedCount: automatic)
  }

  private func applying(
    localEdits edits: [LineEdit],
    to base: [MergeLine],
    rangeStart: Int
  ) -> [MergeLine] {
    var result: [MergeLine] = []
    var cursor = rangeStart
    for edit in edits.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
      result += base[(cursor - rangeStart)..<(edit.range.lowerBound - rangeStart)]
      result += edit.replacement
      cursor = edit.range.upperBound
    }
    result += base[(cursor - rangeStart)...]
    return result
  }

  private func editsIntersect(_ left: Range<Int>, _ right: Range<Int>) -> Bool {
    if left.isEmpty, right.isEmpty { return left.lowerBound == right.lowerBound }
    if left.isEmpty {
      return left.lowerBound >= right.lowerBound && left.lowerBound <= right.upperBound
    }
    if right.isEmpty {
      return right.lowerBound >= left.lowerBound && right.lowerBound <= left.upperBound
    }
    return left.overlaps(right)
  }

  private func groupRange(_ group: [TaggedEdit]) -> Range<Int> {
    let lower = group.map { $0.edit.range.lowerBound }.min() ?? 0
    let upper = group.map { $0.edit.range.upperBound }.max() ?? lower
    return lower..<upper
  }
}

private enum MergeSide {
  case local
  case remote
}

private struct TaggedEdit {
  let side: MergeSide
  let edit: LineEdit
}
