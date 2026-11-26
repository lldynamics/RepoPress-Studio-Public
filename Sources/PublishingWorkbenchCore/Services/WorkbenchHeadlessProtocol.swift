import Foundation

/// JSON values belonging to the versioned local command protocol, independent
/// of any AI vendor's tool-call transport.
enum WorkbenchHeadlessJSON: Codable, Equatable, Sendable {
  case object([String: Self])
  case array([Self])
  case string(String)
  case number(Double)
  case bool(Bool)
  case null

  init(from decoder: any Decoder) throws {
    let value = try decoder.singleValueContainer()
    if value.decodeNil() {
      self = .null
      return
    }
    // A JSON union has no discriminator. Type mismatches select the next
    // alternative; errors within a successfully selected container propagate.
    do {
      self = .bool(try value.decode(Bool.self))
      return
    } catch DecodingError.typeMismatch {}
    do {
      self = .number(try value.decode(Double.self))
      return
    } catch DecodingError.typeMismatch {}
    do {
      self = .string(try value.decode(String.self))
      return
    } catch DecodingError.typeMismatch {}
    do {
      self = .array(try value.decode([Self].self))
      return
    } catch DecodingError.typeMismatch {}
    self = .object(try value.decode([String: Self].self))
  }

  func encode(to encoder: any Encoder) throws {
    var value = encoder.singleValueContainer()
    switch self {
    case .object(let item): try value.encode(item)
    case .array(let item): try value.encode(item)
    case .string(let item): try value.encode(item)
    case .number(let item): try value.encode(item)
    case .bool(let item): try value.encode(item)
    case .null: try value.encodeNil()
    }
  }

  static func encoded<T: Encodable>(_ value: T) throws -> Self {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return try JSONDecoder().decode(Self.self, from: encoder.encode(value))
  }
}

struct WorkbenchHeadlessFailure: Error {
  let code: String
  let message: String

  static func invalid(_ message: String) -> Self {
    Self(code: "invalid_request", message: message)
  }
}

struct WorkbenchHeadlessArguments {
  let values: [String: WorkbenchHeadlessJSON]

  func allowing(_ keys: Set<String>) throws {
    guard Set(values.keys).isSubset(of: keys) else {
      throw WorkbenchHeadlessFailure.invalid("Unknown or unsupported argument.")
    }
  }

  func string(_ key: String, required: Bool = false) throws -> String? {
    guard let value = values[key] else {
      if required { throw WorkbenchHeadlessFailure.invalid("Missing argument: \(key).") }
      return nil
    }
    guard case .string(let text) = value else {
      throw WorkbenchHeadlessFailure.invalid("\(key) must be a string.")
    }
    return text
  }

  func uuid(_ key: String, required: Bool = false) throws -> UUID? {
    guard let text = try string(key, required: required) else { return nil }
    guard let id = UUID(uuidString: text) else {
      throw WorkbenchHeadlessFailure.invalid("\(key) must be a UUID.")
    }
    return id
  }

  func integer(_ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
    guard let value = values[key] else { return fallback }
    guard case .number(let number) = value, number.isFinite,
      number >= Double(range.lowerBound), number <= Double(range.upperBound),
      number.rounded(.towardZero) == number
    else { throw WorkbenchHeadlessFailure.invalid("\(key) is outside its integer range.") }
    return Int(number)
  }

  func bool(_ key: String, default fallback: Bool = false) throws -> Bool {
    guard let value = values[key] else { return fallback }
    guard case .bool(let bool) = value else {
      throw WorkbenchHeadlessFailure.invalid("\(key) must be a boolean.")
    }
    return bool
  }
}
