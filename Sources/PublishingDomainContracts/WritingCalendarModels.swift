import Foundation

/// Civil dates are recorded in the timezone of the save and remain stable later.
public enum WritingCalendarDate {
  public static let defaultFirstDayKey = "2026-10-01"

  public static func defaultStartDate(timeZone: TimeZone = .current) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar.date(from: DateComponents(year: 2026, month: 10, day: 1)) ?? Date()
  }

  public static func dayKey(for date: Date, timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }
}

/// Observed saved-body length changes, including pasted/AI text and undo.
/// Missing records never mean no writing, and these are not newly authored words.
public struct DraftWritingActivityDay: Codable, Hashable, Sendable {
  public let dayKey: String
  public var netWritingUnits: Int
  public var bodySaveCount: Int
  public var addedWritingUnits: Int?
  public var removedWritingUnits: Int?

  public init(
    dayKey: String, netWritingUnits: Int, bodySaveCount: Int, addedWritingUnits: Int? = nil,
    removedWritingUnits: Int? = nil
  ) {
    self.dayKey = dayKey
    self.netWritingUnits = netWritingUnits
    self.bodySaveCount = bodySaveCount
    self.addedWritingUnits = addedWritingUnits
    self.removedWritingUnits = removedWritingUnits
  }

  /// A missing gross pair is sticky unknown evidence, including after an
  /// overflow. Stored Int counters remain compatible with existing readers.
  public var quantifiedTotals: (added: Int, removed: Int)? {
    guard bodySaveCount > 0,
      let added = addedWritingUnits, added >= 0,
      let removed = removedWritingUnits, removed >= 0
    else { return nil }
    return (added, removed)
  }
}

public struct WritingCalendarArticle: Identifiable, Hashable, Sendable {
  public let id: UUID
  public let title: String
  public let currentWritingUnits: Int
  public let publicationDate: Date

  public init(id: UUID, title: String, currentWritingUnits: Int, publicationDate: Date) {
    self.id = id
    self.title = title
    self.currentWritingUnits = currentWritingUnits
    self.publicationDate = publicationDate
  }
}

public struct WritingCalendarChange: Identifiable, Hashable, Sendable {
  public var id: String { article.id.uuidString + ":" + dayKey }
  public let article: WritingCalendarArticle
  public let dayKey: String
  public let netWritingUnits: Int?
  public let addedWritingUnits: Int?
  public let removedWritingUnits: Int?

  public init(article: WritingCalendarArticle, activity: DraftWritingActivityDay) {
    self.article = article
    dayKey = activity.dayKey
    if let totals = activity.quantifiedTotals {
      netWritingUnits = totals.added - totals.removed
      addedWritingUnits = totals.added
      removedWritingUnits = totals.removed
    } else {
      netWritingUnits = nil
      addedWritingUnits = nil
      removedWritingUnits = nil
    }
  }
}

public struct WritingCalendarDay: Identifiable, Hashable, Sendable {
  public var id: String { dayKey }
  public let dayKey: String
  public let date: Date
  public let isInRange: Bool
  public var archivedArticles: [WritingCalendarArticle] = []
  /// Known gross saved-body changes on this civil day, independent of the
  /// articles' publication dates. nil means no quantifiable record, not zero.
  /// When some records lack detail these are known subtotals only.
  public var observedAddedWritingUnits: Int? = nil
  public var observedRemovedWritingUnits: Int? = nil
  public var hasUnquantifiedEditingActivity = false

  public init(dayKey: String, date: Date, isInRange: Bool) {
    self.dayKey = dayKey
    self.date = date
    self.isInRange = isInRange
  }

  public var archivedCurrentWritingUnits: Int? {
    var total = 0
    for article in archivedArticles {
      guard article.currentWritingUnits >= 0 else { return nil }
      let next = total.addingReportingOverflow(article.currentWritingUnits)
      guard !next.overflow else { return nil }
      total = next.partialValue
    }
    return total
  }

  public var hasPositiveObservedWritingActivity: Bool {
    (observedAddedWritingUnits ?? 0) > 0 || (observedRemovedWritingUnits ?? 0) > 0
  }
}

public struct WritingCalendarMonth: Hashable, Sendable {
  public let monthStart: Date
  public let days: [WritingCalendarDay]
  public let undatedArticleCount: Int
  public let rangeArticles: [WritingCalendarArticle]
  public let writingChanges: [WritingCalendarChange]

  public init(
    monthStart: Date, days: [WritingCalendarDay], undatedArticleCount: Int,
    rangeArticles: [WritingCalendarArticle], writingChanges: [WritingCalendarChange]
  ) {
    self.monthStart = monthStart
    self.days = days
    self.undatedArticleCount = undatedArticleCount
    self.rangeArticles = rangeArticles
    self.writingChanges = writingChanges
  }
}

public enum JinfangDualLedgerKind: String, Equatable, Sendable {
  case none
  case publicOnly
  case privateOnly
  case dualOverlap
}

public struct JinfangDualLedgerDayCell: Equatable, Identifiable, Sendable {
  public var id: String { dayKey }
  public let dayKey: String
  public let ledger: JinfangDualLedgerKind
  public let publicArticleCount: Int
  public let publicWritingUnits: Int
  public let privateArticleCount: Int
  public let privateWritingUnits: Int

  public init(
    dayKey: String,
    ledger: JinfangDualLedgerKind,
    publicArticleCount: Int,
    publicWritingUnits: Int,
    privateArticleCount: Int,
    privateWritingUnits: Int
  ) {
    self.dayKey = dayKey
    self.ledger = ledger
    self.publicArticleCount = publicArticleCount
    self.publicWritingUnits = publicWritingUnits
    self.privateArticleCount = privateArticleCount
    self.privateWritingUnits = privateWritingUnits
  }
}

public struct JinfangDualLedgerHeatmapReport: Equatable, Sendable {
  public let cells: [JinfangDualLedgerDayCell]
  public let publicDays: Int
  public let privateDays: Int
  public let overlapDays: Int
  public let publicArticleCount: Int
  public let privateArticleCount: Int
  public let publicWritingUnits: Int
  public let privateWritingUnits: Int

  public var activeDays: Int {
    publicDays + privateDays - overlapDays
  }

  public init(
    cells: [JinfangDualLedgerDayCell],
    publicDays: Int,
    privateDays: Int,
    overlapDays: Int,
    publicArticleCount: Int,
    privateArticleCount: Int,
    publicWritingUnits: Int,
    privateWritingUnits: Int
  ) {
    self.cells = cells
    self.publicDays = publicDays
    self.privateDays = privateDays
    self.overlapDays = overlapDays
    self.publicArticleCount = publicArticleCount
    self.privateArticleCount = privateArticleCount
    self.publicWritingUnits = publicWritingUnits
    self.privateWritingUnits = privateWritingUnits
  }
}
