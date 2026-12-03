import Foundation

/// Appends an Anthropic message while merging consecutive same-role turns:
/// consecutive `"user"` turns place `tool_result` blocks first, and consecutive
/// `"assistant"` turns drop empty text placeholders and place `tool_use` last.
func appendOrMergeAnthropicMessage(
  role: String,
  blocks: [AnthropicContentBlock],
  into messages: inout [AnthropicMessage]
) {
  if role == "user", let last = messages.last, last.role == "user" {
    let combined = last.content + blocks
    let toolResults = combined.filter { $0.type == "tool_result" }
    let otherBlocks = combined.filter { $0.type != "tool_result" }
    messages[messages.count - 1] = AnthropicMessage(
      role: "user",
      content: toolResults + otherBlocks
    )
    return
  }
  if role == "assistant", let last = messages.last, last.role == "assistant" {
    let nonEmpty = (last.content + blocks).filter {
      !($0.type == "text" && $0.text?.isEmpty == true)
    }
    let nonToolUse = nonEmpty.filter { $0.type != "tool_use" }
    let toolUses = nonEmpty.filter { $0.type == "tool_use" }
    let merged = nonToolUse + toolUses
    messages[messages.count - 1] = AnthropicMessage(
      role: "assistant",
      content: merged.isEmpty ? [.text("")] : merged
    )
    return
  }
  messages.append(AnthropicMessage(role: role, content: blocks))
}

/// Anthropic Messages conversations must begin with a `"user"` turn; strip any
/// leading `"assistant"` turns left over after history trimming.
func stripLeadingAssistantMessages(from messages: inout [AnthropicMessage]) {
  while messages.first?.role == "assistant" {
    messages.removeFirst()
  }
}
