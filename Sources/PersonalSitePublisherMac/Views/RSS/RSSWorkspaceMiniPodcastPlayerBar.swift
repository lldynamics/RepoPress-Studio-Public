import PublishingKnowledgeCore
import SwiftUI

struct RSSWorkspaceMiniPodcastPlayerBar: View {
  @ObservedObject var playback: RSSAudioEnclosurePlaybackController
  let onInsertTimestampCitation: () -> Void
  let onReturnToEpisode: () -> Void

  private var episodeTitleText: String {
    playback.activeArticleTitle
      ?? playback.activeEnclosure?.title
      ?? String(localized: "正在收听播客")
  }

  private var displayedDurationSeconds: TimeInterval {
    max(playback.durationSeconds, playback.activeEnclosure?.durationSeconds ?? 0)
  }

  var body: some View {
    if let enclosure = playback.activeEnclosure, playback.hasActiveSession {
      VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
        HStack(spacing: WorkbenchSpacing.control) {
          Button(action: onReturnToEpisode) {
            HStack(spacing: WorkbenchSpacing.tight) {
              Image(systemName: "waveform")
                .foregroundStyle(WorkbenchTheme.brand)
                .accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 2) {
                Text(episodeTitleText)
                  .font(.workbenchItemTitle)
                  .lineLimit(1)
                if let feedTitle = playback.activeFeedTitle {
                  Text(feedTitle)
                    .font(.workbenchMetadata)
                    .foregroundStyle(.workbenchSecondary)
                    .lineLimit(1)
                }
              }
            }
          }
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.control))
          .layoutPriority(1)
          .help("返回该播客所在的 RSS 文章")
          .accessibilityLabel("返回播客节目：\(episodeTitleText)")
          .accessibilityIdentifier("workspace-mini-podcast-return")

          Spacer(minLength: WorkbenchSpacing.control)

          Button {
            playback.skipBackward15()
          } label: {
            Label("快退 15 秒", systemImage: "gobackward.15")
              .frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }
          .labelStyle(.iconOnly)
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .help("快退 15 秒")
          .accessibilityLabel("迷你播放器快退 15 秒")
          .accessibilityIdentifier("workspace-mini-podcast-skip-back-15")

          Button {
            playback.togglePlay(
              url: enclosure.url,
              knownDuration: enclosure.durationSeconds,
              enclosure: enclosure,
              articleID: playback.activeArticleID,
              articleTitle: playback.activeArticleTitle,
              articleLink: playback.activeArticleLink,
              feedTitle: playback.activeFeedTitle,
              allowedLocalDirectoryURL: playback.activeAllowedLocalDirectoryURL,
              enforcesManagedLocalDirectory: playback.activeEnforcesManagedLocalDirectory
            )
          } label: {
            if playback.isLoading {
              ProgressView()
                .controlSize(.small)
            } else {
              Label(
                playback.isPlaying ? "暂停" : "继续播放",
                systemImage: playback.isPlaying ? "pause.fill" : "play.fill"
              )
            }
          }
          .labelStyle(.iconOnly)
          .buttonStyle(.bordered)
          .disabled(playback.isLoading)
          .help(playback.isPlaying ? "暂停播客" : "继续播放播客")
          .accessibilityLabel(
            playback.isLoading
              ? "正在加载播客"
              : (playback.isPlaying ? "暂停播客" : "继续播放播客")
          )
          .accessibilityIdentifier("workspace-mini-podcast-play-toggle")

          Button {
            playback.skipForward15()
          } label: {
            Label("快进 15 秒", systemImage: "goforward.15")
              .frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }
          .labelStyle(.iconOnly)
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .help("快进 15 秒")
          .accessibilityLabel("迷你播放器快进 15 秒")
          .accessibilityIdentifier("workspace-mini-podcast-skip-forward-15")

          Slider(
            value: Binding(
              get: {
                guard playback.durationSeconds > 0 else { return 0 }
                return min(1, playback.elapsedSeconds / playback.durationSeconds)
              },
              set: { fraction in
                playback.seek(to: fraction)
              }
            ),
            in: 0...1
          )
          .frame(minWidth: 96, idealWidth: 150, maxWidth: 200)
          .disabled(playback.durationSeconds <= 0)
          .accessibilityLabel("迷你播放器进度")
          .accessibilityValue(
            "\(RSSAudioEnclosurePlaybackController.formatTime(playback.elapsedSeconds)) / \(RSSAudioEnclosurePlaybackController.formatTime(displayedDurationSeconds))"
          )
          .accessibilityIdentifier("workspace-mini-podcast-slider")

          Text(
            "\(RSSAudioEnclosurePlaybackController.formatTime(playback.elapsedSeconds)) / \(RSSAudioEnclosurePlaybackController.formatTime(displayedDurationSeconds))"
          )
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
          .monospacedDigit()
          .fixedSize()

          Menu {
            ForEach(RSSPodcastPlaybackRate.allCases) { rate in
              Button {
                playback.setPlaybackRate(rate)
              } label: {
                if playback.playbackRate == rate {
                  Label(rate.label, systemImage: "checkmark")
                } else {
                  Text(rate.label)
                }
              }
            }
          } label: {
            Text(playback.playbackRate.label)
              .font(.workbenchMetadata.weight(.medium))
              .monospacedDigit()
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
          .help("切换播客播放倍速（0.75x–2.0x）")
          .accessibilityLabel("迷你播放器倍速")
          .accessibilityValue(playback.playbackRate.label)
          .accessibilityIdentifier("workspace-mini-podcast-rate")

          ViewThatFits(in: .horizontal) {
            insertTimestampMiniButton(compact: false)
            insertTimestampMiniButton(compact: true)
          }

          Button {
            playback.stop()
          } label: {
            Label("关闭播放器", systemImage: "xmark")
              .frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }
          .labelStyle(.iconOnly)
          .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
          .help("停止并收起迷你播客播放器")
          .accessibilityLabel("停止并收起迷你播客播放器")
          .accessibilityIdentifier("workspace-mini-podcast-close")
        }

        if let errorMessage = playback.errorMessage {
          Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
            .font(.workbenchMetadata)
            .foregroundStyle(WorkbenchTheme.warning)
            .accessibilityIdentifier("workspace-mini-podcast-error")
        }
      }
      .padding(.horizontal, WorkbenchSpacing.card)
      .padding(.vertical, WorkbenchSpacing.control)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card))
      .overlay {
        RoundedRectangle(cornerRadius: WorkbenchCornerRadius.card)
          .strokeBorder(.separator.opacity(0.5))
      }
      .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 2)
      .padding(.horizontal, WorkbenchSpacing.card)
      .padding(.vertical, WorkbenchSpacing.tight)
      .accessibilityElement(children: .contain)
      .accessibilityLabel("工作区常驻迷你播客播放器")
      .accessibilityIdentifier("workspace-mini-podcast-bar")
    }
  }

  private func insertTimestampMiniButton(compact: Bool) -> some View {
    Button(action: onInsertTimestampCitation) {
      Label(
        "插入 [\(RSSAudioEnclosurePlaybackController.formatTime(playback.elapsedSeconds))]",
        systemImage: "quote.bubble"
      )
      .workbenchAdaptiveLabelStyle(iconOnly: compact)
      .font(.workbenchMetadata)
      .monospacedDigit()
    }
    .workbenchProminentActionStyle()
    .fixedSize()
    .help("一键将当前播放时间戳与节目引用插入正在编辑的草稿")
    .accessibilityLabel("将当前播放时间戳与节目引用插入正在编辑的草稿")
    .accessibilityIdentifier("workspace-mini-podcast-insert-timestamp")
  }
}
