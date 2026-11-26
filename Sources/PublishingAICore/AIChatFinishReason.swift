import Foundation

/// Provider-neutral reason a model stopped generating.
public enum AIChatFinishReason: Hashable, Sendable {
  case completed
  case outputTokenLimit
  case contextWindowLimit
  case toolCalls
  case contentFilter
  case other(String)

  public init?(providerValue: String?) {
    guard
      let value = providerValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !value.isEmpty
    else {
      return nil
    }
    switch value {
    case "stop", "end_turn", "stop_sequence", "completed":
      self = .completed
    case "length", "max_tokens", "max_output_tokens":
      self = .outputTokenLimit
    case "model_context_window_exceeded":
      self = .contextWindowLimit
    case "tool_calls", "function_call", "tool_use":
      self = .toolCalls
    case "content_filter", "refusal":
      self = .contentFilter
    default:
      self = .other(value)
    }
  }

  public var isTruncated: Bool {
    switch self {
    case .outputTokenLimit, .contextWindowLimit:
      return true
    case .completed, .toolCalls, .contentFilter, .other:
      return false
    }
  }
}
