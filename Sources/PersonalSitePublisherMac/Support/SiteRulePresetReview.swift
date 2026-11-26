import Foundation
import PublishingWorkbenchCore

/// Review and recovery use complete configuration snapshots, including resolved
/// repository identity. Neither path may overwrite edits made after its preview.
enum SiteRulePreset: String, CaseIterable, Identifiable {
  case hexo, hugo, starlight

  var id: String { rawValue }

  var title: String {
    switch self {
    case .hexo: String(localized: "Hexo 规范")
    case .hugo: String(localized: "Hugo 规范")
    case .starlight: String(localized: "Starlight 文档")
    }
  }

  func proposedProfile(from current: SiteProfile) -> SiteProfile {
    var profile = current
    switch self {
    case .hexo:
      profile.frontMatterStyle = .yaml
      profile.dateFormat = "yyyy-MM-dd HH:mm:ss"
      profile.slugValidationRule = .lowercaseKebab
      profile.includeDraftFlagInFrontMatter = false
    case .hugo:
      profile.frontMatterStyle = .yaml
      profile.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXX"
      profile.includeDraftFlagInFrontMatter = true
    case .starlight:
      profile.applyPublishingDefaults(SiteProfile.starlightPublishingDefaults)
    }
    return profile
  }
}

struct SiteRulePresetChange: Identifiable, Equatable {
  enum Field: String, CaseIterable {
    case siteKind, frontMatter, contentRoot, assetRoot, markdownPath, imagePath
    case publicImagePath, dateFormat, draft, cover, slug

    var title: String {
      switch self {
      case .siteKind: String(localized: "站点类型")
      case .frontMatter: String(localized: "文章头信息")
      case .contentRoot: String(localized: "内容目录")
      case .assetRoot: String(localized: "资源目录")
      case .markdownPath: String(localized: "文章路径")
      case .imagePath: String(localized: "图片路径")
      case .publicImagePath: String(localized: "公开图片路径")
      case .dateFormat: String(localized: "日期格式")
      case .draft: String(localized: "包含 draft 字段")
      case .cover: String(localized: "包含封面图字段")
      case .slug: String(localized: "Slug 规则")
      }
    }
  }

  var id: Field { field }
  let field: Field
  let before: String
  let after: String

  static func changes(from current: SiteProfile, to proposed: SiteProfile) -> [Self] {
    var result: [Self] = []
    func add<Value: Equatable>(
      _ field: Field, _ keyPath: KeyPath<SiteProfile, Value>, format: (Value) -> String
    ) {
      let before = current[keyPath: keyPath]
      let after = proposed[keyPath: keyPath]
      guard before != after else { return }
      result.append(Self(field: field, before: format(before), after: format(after)))
    }
    func enabled(_ value: Bool) -> String {
      value ? String(localized: "开启") : String(localized: "关闭")
    }
    add(.siteKind, \.siteKind) { $0.localizedDisplayName }
    add(.frontMatter, \.frontMatterStyle) { $0.localizedDisplayName }
    add(.contentRoot, \.contentRoot) { $0 }
    add(.assetRoot, \.assetRoot) { $0 }
    add(.markdownPath, \.markdownPathPattern) { $0 }
    add(.imagePath, \.imagePathPattern) { $0 }
    add(.publicImagePath, \.publicImagePathPattern) { $0 }
    add(.dateFormat, \.dateFormat) { $0 }
    add(.draft, \.includeDraftFlagInFrontMatter, format: enabled)
    add(.cover, \.includeCoverInFrontMatter, format: enabled)
    add(.slug, \.slugValidationRule) { $0.localizedDisplayName }
    return result
  }
}

struct SiteRulePresetConfirmation: Identifiable {
  let target: SiteOperationConfirmationTarget
  let preset: SiteRulePreset
  let proposedProfile: SiteProfile
  let changes: [SiteRulePresetChange]
  var id: UUID { target.id }

  init(profile: SiteProfile, preset: SiteRulePreset) {
    target = SiteOperationConfirmationTarget(profile: profile)
    self.preset = preset
    proposedProfile = preset.proposedProfile(from: profile)
    changes = SiteRulePresetChange.changes(from: profile, to: proposedProfile)
  }
}

struct SiteRulePresetReviewState {
  private(set) var pending: SiteRulePresetConfirmation?
  private(set) var isInvalidated = false
  private(set) var recovery: Recovery?

  struct Recovery {
    let target: SiteOperationConfirmationTarget
    let originalProfile: SiteProfile
  }

  mutating func begin(_ preset: SiteRulePreset, profile: SiteProfile) {
    pending = SiteRulePresetConfirmation(profile: profile, preset: preset)
    isInvalidated = false
  }

  mutating func cancel() {
    pending = nil
    isInvalidated = false
  }

  mutating func observe(_ profile: SiteProfile) {
    if let pending, !pending.target.matches(profile) { isInvalidated = true }
    if let recovery, !recovery.target.matches(profile) { self.recovery = nil }
  }

  func canApply(to profile: SiteProfile) -> Bool {
    guard let pending, !isInvalidated, !pending.changes.isEmpty else { return false }
    return pending.target.matches(profile)
      && (pending.preset != .starlight || profile.siteKind == .astro)
  }

  /// The UI writes this returned profile in one binding update on the main actor.
  mutating func confirm(current profile: SiteProfile) -> SiteProfile? {
    guard canApply(to: profile), let pending else { return nil }
    let proposed = pending.proposedProfile
    recovery = Recovery(
      target: SiteOperationConfirmationTarget(profile: proposed), originalProfile: profile)
    cancel()
    return proposed
  }

  mutating func undo(current profile: SiteProfile) -> SiteProfile? {
    guard let recovery, recovery.target.matches(profile) else {
      self.recovery = nil
      return nil
    }
    self.recovery = nil
    return recovery.originalProfile
  }
}
