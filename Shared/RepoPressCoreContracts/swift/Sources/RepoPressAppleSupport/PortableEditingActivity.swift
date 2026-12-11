import CryptoKit
import Foundation

/// Validation and merge errors for cross-platform editing activity bundles.
public enum PortableEditingActivityError: Error, Equatable, Sendable {
  case invalidRecord
  case conflictingIdentity
  case unsupportedVersion
}

/// Common wire contract. Events are immutable character differences; counters
/// are monotonic Mac daily snapshots in a different unit. Never add the units.
public struct PortableEditingActivityRecord: Codable, Hashable, Sendable {
  public var id: String
  public var kind: String
  public var metric: String
  public var platform: String
  public var originDraftID: UUID
  public var originProfileID: UUID?
  public var deviceID: UUID?
  public var dayKey: String
  public var timeZoneID: String?
  public var occurredAtSeconds: Double?
  public var wasPrivate: Bool
  public var inserted: Int?
  public var deleted: Int?
  public var revision: Int?
  public var net: Int?
  public var beforeDigest: String?
  public var afterDigest: String?

  public init(
    id: String,
    kind: String,
    metric: String,
    platform: String,
    originDraftID: UUID,
    originProfileID: UUID? = nil,
    deviceID: UUID? = nil,
    dayKey: String,
    timeZoneID: String? = nil,
    occurredAtSeconds: Double? = nil,
    wasPrivate: Bool = false,
    inserted: Int? = nil,
    deleted: Int? = nil,
    revision: Int? = nil,
    net: Int? = nil,
    beforeDigest: String? = nil,
    afterDigest: String? = nil
  ) {
    self.id = id
    self.kind = kind
    self.metric = metric
    self.platform = platform
    self.originDraftID = originDraftID
    self.originProfileID = originProfileID
    self.deviceID = deviceID
    self.dayKey = dayKey
    self.timeZoneID = timeZoneID
    self.occurredAtSeconds = occurredAtSeconds
    self.wasPrivate = wasPrivate
    self.inserted = inserted
    self.deleted = deleted
    self.revision = revision
    self.net = net
    self.beforeDigest = beforeDigest
    self.afterDigest = afterDigest
  }

  public static func counterID(draftID: UUID, dayKey: String) -> String {
    let key = "macos|mac-writing-unit-v1|\(draftID.uuidString.lowercased())|\(dayKey)"
    return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  public func validate() throws {
    guard PortableEditingActivityBundle.date(for: dayKey, timeZone: .gmt) != nil else {
      throw PortableEditingActivityError.invalidRecord
    }
    func validCount(_ value: Int?) -> Bool {
      value.map { (0...1_000_000_000).contains($0) } ?? true
    }
    guard validCount(inserted), validCount(deleted), (inserted == nil) == (deleted == nil) else {
      throw PortableEditingActivityError.invalidRecord
    }
    switch kind {
    case "event":
      guard platform == "ios",
        metric == "swift-character-v1",
        deviceID != nil,
        originProfileID != nil,
        let uuid = UUID(uuidString: id),
        id == uuid.uuidString.lowercased(),
        let seconds = occurredAtSeconds,
        seconds.isFinite,
        (-62_135_596_800...253_402_300_799).contains(seconds),
        let zoneID = timeZoneID,
        let zone = TimeZone(identifier: zoneID),
        PortableEditingActivityBundle.dayKey(
          for: Date(timeIntervalSince1970: seconds),
          timeZone: zone
        ) == dayKey,
        inserted != nil,
        deleted != nil,
        revision == nil,
        net == nil,
        Self.isDigest(beforeDigest),
        Self.isDigest(afterDigest)
      else { throw PortableEditingActivityError.invalidRecord }
    case "daily-counter":
      guard platform == "macos",
        metric == "mac-writing-unit-v1",
        id == Self.counterID(draftID: originDraftID, dayKey: dayKey),
        let revision,
        (1...1_000_000_000).contains(revision),
        let net,
        (-1_000_000_000...1_000_000_000).contains(net),
        deviceID == nil,
        timeZoneID == nil,
        occurredAtSeconds == nil,
        beforeDigest == nil,
        afterDigest == nil
      else { throw PortableEditingActivityError.invalidRecord }
      if let inserted, let deleted, inserted - deleted != net {
        throw PortableEditingActivityError.invalidRecord
      }
    default:
      throw PortableEditingActivityError.invalidRecord
    }
  }

  private static func isDigest(_ value: String?) -> Bool {
    guard let value else { return false }
    return value.utf8.count == 64
      && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, kind, metric, platform, originDraftID, originProfileID, deviceID, dayKey, timeZoneID
    case occurredAtSeconds, wasPrivate, inserted, deleted, revision, net, beforeDigest, afterDigest
  }

  public init(from decoder: Decoder) throws {
    try PortableEditingActivityBundle.checkKeys(
      decoder,
      allowed: Set(CodingKeys.allCases.map(\.rawValue))
    )
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    kind = try container.decode(String.self, forKey: .kind)
    metric = try container.decode(String.self, forKey: .metric)
    platform = try container.decode(String.self, forKey: .platform)
    originDraftID = try container.decode(UUID.self, forKey: .originDraftID)
    originProfileID = try container.decodeIfPresent(UUID.self, forKey: .originProfileID)
    deviceID = try container.decodeIfPresent(UUID.self, forKey: .deviceID)
    dayKey = try container.decode(String.self, forKey: .dayKey)
    timeZoneID = try container.decodeIfPresent(String.self, forKey: .timeZoneID)
    occurredAtSeconds = try container.decodeIfPresent(Double.self, forKey: .occurredAtSeconds)
    wasPrivate = try container.decode(Bool.self, forKey: .wasPrivate)
    inserted = try container.decodeIfPresent(Int.self, forKey: .inserted)
    deleted = try container.decodeIfPresent(Int.self, forKey: .deleted)
    revision = try container.decodeIfPresent(Int.self, forKey: .revision)
    net = try container.decodeIfPresent(Int.self, forKey: .net)
    beforeDigest = try container.decodeIfPresent(String.self, forKey: .beforeDigest)
    afterDigest = try container.decodeIfPresent(String.self, forKey: .afterDigest)
    try validate()
  }
}

/// Versioned container for portable cross-device editing activity records.
public struct PortableEditingActivityBundle: Codable, Hashable, Sendable {
  public var version = 1
  public var privateHistory: Bool
  public var records: [PortableEditingActivityRecord]

  public init(privateHistory: Bool = false, records: [PortableEditingActivityRecord] = []) {
    self.privateHistory = privateHistory
    self.records = records
  }

  public func validated() throws -> Self {
    guard version == 1 else { throw PortableEditingActivityError.unsupportedVersion }
    guard records.count <= 50_000 else { throw PortableEditingActivityError.invalidRecord }
    var seen = Set<String>()
    for record in records {
      guard seen.insert(record.id).inserted else {
        throw PortableEditingActivityError.conflictingIdentity
      }
      try record.validate()
    }
    return self
  }

  public func merging(_ other: Self) throws -> Self {
    _ = try validated()
    _ = try other.validated()
    var values = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
    for incoming in other.records {
      guard let existing = values[incoming.id] else {
        values[incoming.id] = incoming
        continue
      }
      if existing == incoming { continue }
      guard existing.kind == "daily-counter",
        incoming.kind == "daily-counter",
        existing.originDraftID == incoming.originDraftID,
        existing.dayKey == incoming.dayKey,
        existing.originProfileID == incoming.originProfileID,
        existing.wasPrivate == incoming.wasPrivate,
        let existingRevision = existing.revision,
        let incomingRevision = incoming.revision,
        existingRevision != incomingRevision
      else { throw PortableEditingActivityError.conflictingIdentity }
      let older = existingRevision < incomingRevision ? existing : incoming
      let newer = existingRevision < incomingRevision ? incoming : existing
      if let old = older.inserted, let new = newer.inserted, old > new {
        throw PortableEditingActivityError.conflictingIdentity
      }
      if let old = older.deleted, let new = newer.deleted, old > new {
        throw PortableEditingActivityError.conflictingIdentity
      }
      values[incoming.id] = newer
    }
    let result = Self(
      privateHistory: privateHistory || other.privateHistory,
      records: values.values.sorted { $0.id < $1.id }
    )
    return try result.validated()
  }

  public static func dayKey(for date: Date, timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let components = calendar.dateComponents([.year, .month, .day], from: date)
    return String(
      format: "%04d-%02d-%02d",
      components.year ?? 0,
      components.month ?? 0,
      components.day ?? 0
    )
  }

  public static func date(for dayKey: String, timeZone: TimeZone) -> Date? {
    guard dayKey.utf8.count == 10 else { return nil }
    let parts = dayKey.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3, (1...9999).contains(parts[0]) else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    guard let date = calendar.date(
      from: DateComponents(year: parts[0], month: parts[1], day: parts[2])
    ), Self.dayKey(for: date, timeZone: timeZone) == dayKey else {
      return nil
    }
    return date
  }

  private enum CodingKeys: String, CodingKey {
    case version, privateHistory, records
  }

  private struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
  }

  static func checkKeys(_ decoder: Decoder, allowed: Set<String>) throws {
    let container = try decoder.container(keyedBy: AnyKey.self)
    for key in container.allKeys where try container.decodeNil(forKey: key) {
      throw PortableEditingActivityError.invalidRecord
    }
    let keys = container.allKeys.map(\.stringValue)
    guard Set(keys).isSubset(of: allowed) else {
      throw PortableEditingActivityError.invalidRecord
    }
  }

  public init(from decoder: Decoder) throws {
    try Self.checkKeys(decoder, allowed: ["version", "privateHistory", "records"])
    let container = try decoder.container(keyedBy: CodingKeys.self)
    version = try container.decode(Int.self, forKey: .version)
    privateHistory = try container.decode(Bool.self, forKey: .privateHistory)
    records = try container.decode([PortableEditingActivityRecord].self, forKey: .records)
    _ = try validated()
  }
}
