import Foundation

/// Appends an Anthropic message while merging consecutive `"user"` turns
/// (such as parallel `tool_result` blocks) and placing `tool_result` blocks first.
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
  messages.append(AnthropicMessage(role: role, content: blocks))
}
