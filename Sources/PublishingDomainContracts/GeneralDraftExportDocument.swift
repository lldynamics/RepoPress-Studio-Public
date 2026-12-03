import Foundation

public struct GeneralDraftExportDocument: Equatable, Sendable {
  public var suggestedFilename: String
  public var markdown: String

  public init(suggestedFilename: String, markdown: String) {
    self.suggestedFilename = suggestedFilename
    self.markdown = markdown
  }
}
