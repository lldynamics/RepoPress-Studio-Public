import AppKit
import Foundation
import PublishingKnowledgeCore
import SwiftUI

struct RSSAudioEnclosurePlayerBar: View {
  let enclosure: RSSArticleEnclosure
  let articleID: String?
  let articleTitle: String
  let articleLink: URL?
  let feedTitle: String?
  var allowsPrivateNetworkAccess: Bool = false
  var allowedLocalDirectoryURL: URL? = nil
  var enforcesManagedLocalDirectory: Bool = false
  var chapters: [RSSPodcastChapter] = []
  var onInsertTimestampCitation: (() -> Void)? = nil
  @ObservedObject private var playback: RSSAudioEnclosurePlaybackController
  @State private var showsQueuePopover = false
  @State private var showsTranscriptPopover = false
  @State private var isTranscribing = false
  @State private var transcriptResult: RSSPodcastTranscriptResult?
  @State private var transcriptError: String?

  init(
    enclosure: RSSArticleEnclosure,
    articleID: String? = nil,
    articleTitle: String,
    articleLink: URL? = nil,
    feedTitle: String? = nil,
    allowsPrivateNetworkAccess: Bool = false,
    allowedLocalDirectoryURL: URL? = nil,
    enforcesManagedLocalDirectory: Bool = false,
    chapters: [RSSPodcastChapter] = [],
    onInsertTimestampCitation: (() -> Void)? = nil,
    controller: RSSAudioEnclosurePlaybackController = .shared
  ) {
    self.enclosure = enclosure
    self.articleID = articleID
    self.articleTitle = articleTitle
    self.articleLink = articleLink
    self.feedTitle = feedTitle
    self.allowsPrivateNetworkAccess = allowsPrivateNetworkAccess
    self.allowedLocalDirectoryURL = allowedLocalDirectoryURL
    self.enforcesManagedLocalDirectory = enforcesManagedLocalDirectory
    self.chapters = chapters
    self.onInsertTimestampCitation = onInsertTimestampCitation
    _playback = ObservedObject(wrappedValue: controller)
  }

  private var isPlayableEnclosureURL: Bool {
    RSSAudioEnclosurePlaybackController.isPlayableRemoteOrLocalURL(
      enclosure.url,
      allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
      allowedLocalDirectoryURL: allowedLocalDirectoryURL,
      enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
    )
  }

  private var isCurrentEnclosure: Bool {
    playback.currentURL == enclosure.url || playback.loadingURL == enclosure.url
  }

  private var isEnclosurePlaying: Bool {
    isCurrentEnclosure && playback.isPlaying
  }

  private var isEnclosureLoading: Bool {
    isCurrentEnclosure && playback.isLoading
  }

  private var displayedElapsedSeconds: TimeInterval {
    if isCurrentEnclosure {
      return playback.elapsedSeconds
    }
    return playback.savedProgressSeconds(for: enclosure.url) ?? 0
  }

  private var displayedDurationSeconds: TimeInterval {
    isCurrentEnclosure
      ? max(playback.durationSeconds, enclosure.durationSeconds ?? 0)
      : (enclosure.durationSeconds ?? 0)
  }

  private var displayedErrorMessage: String? {
    playback.failedURL == enclosure.url ? playback.errorMessage : nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
      HStack(spacing: WorkbenchSpacing.control) {
        Button {
          playback.skipBackward15()
        } label: {
          Label("快退 15 秒", systemImage: "gobackward.15")
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .labelStyle(.iconOnly)
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .disabled(!isCurrentEnclosure)
        .help("快退 15 秒")
        .accessibilityLabel("播客快退 15 秒")
        .accessibilityIdentifier("rss-audio-skip-back-15")

        Button {
          playback.togglePlay(
            url: enclosure.url,
            knownDuration: enclosure.durationSeconds,
            enclosure: enclosure,
            articleID: articleID,
            articleTitle: articleTitle,
            articleLink: articleLink,
            feedTitle: feedTitle,
            allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
            allowedLocalDirectoryURL: allowedLocalDirectoryURL,
            enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
          )
        } label: {
          if isEnclosureLoading {
            ProgressView()
              .controlSize(.small)
          } else {
            Label(
              isEnclosurePlaying ? "暂停" : "播放",
              systemImage: isEnclosurePlaying ? "pause.fill" : "play.fill"
            )
          }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .disabled(!isPlayableEnclosureURL || isEnclosureLoading)
        .help(isEnclosurePlaying ? "暂停音频播客" : "播放音频播客")
        .accessibilityLabel(
          isEnclosureLoading
            ? "正在加载音频播客"
            : (isEnclosurePlaying ? "暂停音频播客" : "播放音频播客")
        )
        .accessibilityIdentifier("rss-audio-play-toggle")

        Button {
          playback.skipForward15()
        } label: {
          Label("快进 15 秒", systemImage: "goforward.15")
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .labelStyle(.iconOnly)
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .disabled(!isCurrentEnclosure)
        .help("快进 15 秒")
        .accessibilityLabel("播客快进 15 秒")
        .accessibilityIdentifier("rss-audio-skip-forward-15")

        VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
          HStack(spacing: WorkbenchSpacing.control) {
            Text(enclosure.title ?? "音频节目：\(articleTitle)")
              .font(.workbenchItemTitle)
              .lineLimit(1)
            Spacer(minLength: WorkbenchSpacing.tight)
            secondaryPlayerControls
          }
          HStack(spacing: WorkbenchSpacing.control) {
            Slider(
              value: Binding(
                get: {
                  guard displayedDurationSeconds > 0 else { return 0 }
                  return min(1, displayedElapsedSeconds / displayedDurationSeconds)
                },
                set: { fraction in
                  guard isCurrentEnclosure else { return }
                  playback.seek(to: fraction)
                }
              ),
              in: 0...1
            )
            .frame(minWidth: 100)
            .disabled(!isCurrentEnclosure || playback.durationSeconds <= 0)
            .accessibilityLabel("音频播放进度")
            .accessibilityValue(
              "\(RSSAudioEnclosurePlaybackController.formatTime(displayedElapsedSeconds)) / \(RSSAudioEnclosurePlaybackController.formatTime(displayedDurationSeconds))"
            )
            .accessibilityIdentifier("rss-audio-progress-slider")

            Text(
              "\(RSSAudioEnclosurePlaybackController.formatTime(displayedElapsedSeconds)) / \(RSSAudioEnclosurePlaybackController.formatTime(displayedDurationSeconds))"
            )
            .font(.workbenchMetadata)
            .foregroundStyle(.workbenchSecondary)
            .monospacedDigit()
            .fixedSize()
          }
        }
      }

      if let displayedErrorMessage {
        Label(displayedErrorMessage, systemImage: "exclamationmark.triangle.fill")
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.warning)
          .accessibilityIdentifier("rss-audio-error-message")
      }
    }
    .padding(.horizontal, WorkbenchSpacing.control)
    .padding(.vertical, WorkbenchSpacing.tight)
    .background(
      .regularMaterial,
      in: RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkbenchCornerRadius.control)
        .strokeBorder(.separator.opacity(0.45))
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("rss-audio-player-bar")
  }

  private var secondaryPlayerControls: some View {
    WorkbenchFlowLayout(spacing: WorkbenchSpacing.control, lineSpacing: WorkbenchSpacing.tight) {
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
      .accessibilityLabel("播客播放倍速")
      .accessibilityValue(playback.playbackRate.label)
      .accessibilityIdentifier("rss-audio-rate-menu")

      if !chapters.isEmpty {
        Menu {
          ForEach(chapters) { chapter in
            Button {
              if !isCurrentEnclosure {
                playback.togglePlay(
                  url: enclosure.url,
                  knownDuration: enclosure.durationSeconds,
                  enclosure: enclosure,
                  articleID: articleID,
                  articleTitle: articleTitle,
                  articleLink: articleLink,
                  feedTitle: feedTitle,
                  allowsPrivateNetworkAccess: allowsPrivateNetworkAccess,
                  allowedLocalDirectoryURL: allowedLocalDirectoryURL,
                  enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
                )
              }
              playback.seek(toSeconds: chapter.startSeconds)
            } label: {
              Text(
                verbatim:
                  "\(RSSAudioEnclosurePlaybackController.formatTime(chapter.startSeconds))  \(chapter.title)"
              )
            }
          }
        } label: {
          Label("章节（\(Int64(chapters.count))）", systemImage: "list.bullet.indent")
            .font(.workbenchMetadata)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("按节目章节时间戳快速跳转")
        .accessibilityIdentifier("rss-audio-chapters-menu")
      }

      Button {
        showsQueuePopover.toggle()
      } label: {
        Label(
          playback.upNextQueue.isEmpty
            ? String(localized: "待播")
            : String(localized: "待播（\(Int64(playback.upNextQueue.count))）"),
          systemImage: "text.line.first.and.arrowtriangle.forward"
        )
        .font(.workbenchMetadata)
      }
      .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
      .fixedSize()
      .help("查看待播队列或将当前节目加入待播")
      .accessibilityIdentifier("rss-audio-queue-button")
      .popover(isPresented: $showsQueuePopover, arrowEdge: .bottom) {
        queuePopoverContent
      }

      if enclosure.url.isFileURL, isPlayableEnclosureURL {
        Button {
          showsTranscriptPopover.toggle()
        } label: {
          Label("转文字", systemImage: "waveform.badge.magnifyingglass")
            .font(.workbenchMetadata)
        }
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .fixedSize()
        .help("使用 macOS 端侧离线语音识别提取带时间戳的播客文稿")
        .accessibilityIdentifier("rss-audio-transcript-button")
        .popover(isPresented: $showsTranscriptPopover, arrowEdge: .bottom) {
          transcriptPopoverContent
        }
      }

      if isCurrentEnclosure, let onInsertTimestampCitation {
        Button(action: onInsertTimestampCitation) {
          Label("插入时间戳", systemImage: "quote.bubble")
            .font(.workbenchMetadata)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .help("一键将当前播放时间戳与节目引用插入正在编辑的草稿")
        .accessibilityLabel("插入当前播放时间戳与节目引用到草稿")
        .accessibilityIdentifier("rss-audio-insert-timestamp")
      }

      let canStopCurrentEnclosure =
        isCurrentEnclosure
        && (playback.isPlaying || playback.isLoading || playback.elapsedSeconds > 0)
      if canStopCurrentEnclosure {
        Button {
          playback.stop()
        } label: {
          Label("停止", systemImage: "stop.fill")
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .labelStyle(.iconOnly)
        .buttonStyle(WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge))
        .help("停止播放")
        .accessibilityLabel("停止音频播客")
        .accessibilityIdentifier("rss-audio-stop")
      }
    }
  }

  private var queuePopoverContent: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Text("播客待播队列")
          .font(.workbenchHeadline)
        Spacer()
        Button("加入待播") {
          playback.enqueueLast(
            RSSPodcastQueuedEpisode(
              enclosure: enclosure,
              articleID: articleID,
              articleTitle: articleTitle,
              articleLink: articleLink,
              feedTitle: feedTitle,
              allowsPrivateNetworkAccess: allowsPrivateNetworkAccess
            )
          )
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!isPlayableEnclosureURL)
        .accessibilityIdentifier("rss-audio-enqueue-button")
      }
      Divider()
      if playback.upNextQueue.isEmpty {
        Text("待播队列为空。加入节目后，当前单集播完会自动续播下一集。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: WorkbenchSpacing.tight) {
            ForEach(playback.upNextQueue) { item in
              HStack(spacing: WorkbenchSpacing.tight) {
                Text(item.articleTitle)
                  .font(.workbenchBody)
                  .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                  playback.removeFromUpNext(id: item.id)
                } label: {
                  Image(systemName: "xmark")
                    .font(.system(size: WorkbenchIconSize.indicator))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(
                  WorkbenchFocusRingButtonStyle(cornerRadius: WorkbenchCornerRadius.badge)
                )
                .help("从待播队列移除")
                .accessibilityLabel("从待播队列移除")
              }
            }
          }
        }
        .frame(maxHeight: 200)
        HStack {
          Button("播放下一集") {
            _ = playback.playNextInQueue(
              allowedLocalDirectoryURL: allowedLocalDirectoryURL,
              enforcesManagedLocalDirectory: enforcesManagedLocalDirectory
            )
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          Spacer()
          Button("清空队列") { playback.clearUpNextQueue() }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(width: 320)
  }

  private var transcriptPopoverContent: some View {
    VStack(alignment: .leading, spacing: WorkbenchSpacing.control) {
      HStack {
        Text("端侧语音转文字")
          .font(.workbenchHeadline)
        Spacer()
        if isTranscribing {
          ProgressView().controlSize(.small)
        } else {
          Button(transcriptResult == nil ? "开始离线识别" : "重新识别") {
            startTranscription()
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .accessibilityIdentifier("rss-audio-start-transcription")
        }
      }
      if let transcriptError {
        Text(transcriptError)
          .font(.workbenchMetadata)
          .foregroundStyle(WorkbenchTheme.warning)
      } else if let transcriptResult {
        ScrollView {
          Text(transcriptResult.formattedMarkdown())
            .font(.workbenchBody)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 240)
        Button("复制带时间戳文稿") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(transcriptResult.formattedMarkdown(), forType: .string)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      } else {
        Text("仅使用本机已下载的离线语音模型处理本地缓存音频，不向云端上传音频。")
          .font(.workbenchMetadata)
          .foregroundStyle(.workbenchSecondary)
      }
    }
    .padding(WorkbenchSpacing.content)
    .frame(width: 380)
  }

  private func startTranscription() {
    guard isPlayableEnclosureURL else { return }
    isTranscribing = true
    transcriptError = nil
    let url = enclosure.url
    let title = articleTitle
    Task { @MainActor in
      defer { isTranscribing = false }
      do {
        transcriptResult = try await RSSPodcastTranscriptionService.transcribeLocalAudio(
          at: url,
          episodeTitle: title
        )
      } catch {
        transcriptError = error.localizedDescription
      }
    }
  }
}
