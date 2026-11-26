import Foundation

public enum AIPublishingTruncationNotice {
  public static var marker: String {
    CoreL10n.text("此回复因达到输出长度或上下文上限被截断，内容不完整。")
  }

  public static var blockedEdit: String {
    CoreL10n.text(
      "AI 回复达到输出长度或上下文上限，结果不完整，无法应用。请缩小处理范围，或调整“设置 → AI 与写作 → 参数与网络”中的最大输出 Tokens 后重试。"
    )
  }

  public static var actionCompleted: String { marker }

  public static func previewGenerated(actionName: String) -> String {
    CoreL10n.format("%@预览已生成，但回复因达到输出长度或上下文上限被截断，内容不完整。", actionName)
  }
}

enum AIPublishingTruncatedResultError: LocalizedError {
  case incomplete

  var errorDescription: String? { AIPublishingTruncationNotice.blockedEdit }
}
