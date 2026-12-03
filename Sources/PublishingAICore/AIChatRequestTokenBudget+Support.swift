import Foundation

extension AIChatRequestTokenBudget {
  /// Returns the trailing `assistant(tool_calls)` + matching `tool` result
  /// message indexes when the conversation ends in an open tool-call turn.
  func trailingToolGroup(in messages: [AIChatMessage]) -> [Int] {
    guard let lastIndex = messages.indices.last else { return [] }
    let latestUserIndex = messages.lastIndex { $0.role.lowercased() == "user" }
    if let latestUserIndex, lastIndex <= latestUserIndex {
      return []
    }
    guard messages[lastIndex].role.lowercased() == "tool" else {
      return []
    }
    let group = protocolGroup(containing: lastIndex, in: messages)
    let hasAssistantToolCall = group.contains {
      messages[$0].role.lowercased() == "assistant"
        && messages[$0].toolCalls?.isEmpty == false
    }
    guard hasAssistantToolCall else { return [] }
    if let latestUserIndex, group.contains(where: { $0 <= latestUserIndex }) {
      return []
    }
    return group
  }

  func mandatoryTrailingToolMinimum(
    in messages: [AIChatMessage],
    indexes: [Int]
  ) -> Int {
    indexes.reduce(0) { partial, index in
      partial
        + messageTokenCount(
          clippedMessage(messages[index], maximumTokens: minimumMessageTokens)
        )
    }
  }

  func admitTrailingToolGroup(
    _ indexes: [Int],
    from messages: [AIChatMessage],
    into selected: inout [Int: AIChatMessage],
    used: inout Int,
    promptLimit: Int
  ) {
    guard !indexes.isEmpty else { return }
    let remaining = promptLimit - used
    let groupCost = indexes.reduce(0) { $0 + messageTokenCount(messages[$1]) }
    if groupCost <= remaining {
      for index in indexes {
        selected[index] = messages[index]
      }
      used += groupCost
      return
    }

    let minCosts = indexes.map {
      messageTokenCount(clippedMessage(messages[$0], maximumTokens: minimumMessageTokens))
    }
    for (offset, index) in indexes.enumerated() {
      let remainingMinCost = minCosts.dropFirst(offset + 1).reduce(0, +)
      let allowance = max(minimumMessageTokens, promptLimit - used - remainingMinCost)
      let message = messages[index]
      let fitted =
        messageTokenCount(message) <= allowance
        ? message
        : clippedMessage(message, maximumTokens: allowance)
      selected[index] = fitted
      used += messageTokenCount(fitted)
    }
  }

  func fitMandatoryGroup(
    _ group: [AIChatMessage],
    remainingTokens: Int
  ) -> [AIChatMessage] {
    let minCosts = group.map {
      messageTokenCount(clippedMessage($0, maximumTokens: minimumMessageTokens))
    }
    var used = 0
    var fittedGroup: [AIChatMessage] = []
    for (offset, message) in group.enumerated() {
      let remainingMinCost = minCosts.dropFirst(offset + 1).reduce(0, +)
      let allowance = max(minimumMessageTokens, remainingTokens - used - remainingMinCost)
      let fitted =
        messageTokenCount(message) <= allowance
        ? message
        : clippedMessage(message, maximumTokens: allowance)
      fittedGroup.append(fitted)
      used += messageTokenCount(fitted)
    }
    return fittedGroup
  }

  func finalClip(
    _ messages: [AIChatMessage],
    maximumTokens: Int
  ) -> [AIChatMessage] {
    guard !messages.isEmpty else { return [] }
    let mandatoryTrailingGroup = Set(trailingToolGroup(in: messages))
    let firstSystemIndex = messages.firstIndex { $0.role.lowercased() == "system" }
    let latestUserIndex = messages.lastIndex { $0.role.lowercased() == "user" }
    var result: [AIChatMessage] = []
    var used = 0
    var index = 0
    while index < messages.count {
      let message = messages[index]
      let remaining = maximumTokens - used
      let isMandatory =
        index == firstSystemIndex
        || index == latestUserIndex
        || mandatoryTrailingGroup.contains(index)
      if remaining < minimumMessageTokens && !isMandatory {
        index += 1
        continue
      }
      let group = protocolGroup(containing: index, in: messages)
      if group.count > 1 {
        let groupCost = group.reduce(0) { $0 + messageTokenCount(messages[$1]) }
        let isMandatoryGroup = group.contains { mandatoryTrailingGroup.contains($0) }
        if groupCost <= remaining {
          result.append(contentsOf: group.map { messages[$0] })
          used += groupCost
        } else if isMandatoryGroup {
          let clippedGroup = fitMandatoryGroup(
            group.map { messages[$0] },
            remainingTokens: remaining
          )
          result.append(contentsOf: clippedGroup)
          used += clippedGroup.reduce(0) { $0 + messageTokenCount($1) }
        }
        index = (group.last ?? index) + 1
        continue
      }
      let candidate =
        isMandatory || messageTokenCount(message) > remaining
        ? clippedMessage(message, maximumTokens: remaining)
        : message
      let cost = messageTokenCount(candidate)
      guard isMandatory || (cost <= remaining && cost > messageOverhead) else {
        index += 1
        continue
      }
      result.append(candidate)
      used += cost
      index += 1
    }
    return result
  }
}
