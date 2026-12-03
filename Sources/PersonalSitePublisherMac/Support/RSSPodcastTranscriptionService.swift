import AVFAudio
import CoreMedia
import Foundation
@preconcurrency import Speech
import os

struct RSSPodcastTranscriptSegment: Identifiable, Equatable, Sendable {
  let id: String
  let startSeconds: TimeInterval
  let durationSeconds: TimeInterval
  let text: String

  init(startSeconds: TimeInterval, durationSeconds: TimeInterval, text: String) {
    self.startSeconds = max(0, startSeconds)
    self.durationSeconds = max(0, durationSeconds)
    self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    self.id = "\(Int(startSeconds * 100)):\(self.text.prefix(24))"
  }
}

struct RSSPodcastTranscriptResult: Equatable, Sendable {
  let episodeTitle: String
  let localeIdentifier: String
  let segments: [RSSPodcastTranscriptSegment]
  let fullText: String

  func formattedMarkdown() -> String {
    var lines = ["## \(episodeTitle)", ""]
    if segments.isEmpty {
      lines.append(fullText)
    } else {
      for segment in segments where !segment.text.isEmpty {
        let timeLabel = RSSAudioEnclosurePlaybackController.formatTime(segment.startSeconds)
        lines.append("- **[\(timeLabel)]** \(segment.text)")
      }
    }
    return lines.joined(separator: "\n")
  }
}

enum RSSPodcastTranscriptionError: LocalizedError, Equatable {
  case localAudioRequired
  case permissionDenied
  case recognizerUnavailable
  case onDeviceRecognitionUnsupported
  case transcriptionFailed(String)

  var errorDescription: String? {
    switch self {
    case .localAudioRequired:
      return String(localized: "仅支持对已缓存的本地音频文件进行端侧转文字。")
    case .permissionDenied:
      return String(localized: "未获得 macOS 语音识别权限，请在系统设置中授权。")
    case .recognizerUnavailable:
      return String(localized: "当前语言的语音识别服务不可用。")
    case .onDeviceRecognitionUnsupported:
      return String(localized: "当前语言未安装端侧离线语音识别模型，已停止以避免上传音频。")
    case .transcriptionFailed(let reason):
      return String(format: String(localized: "音频转文字失败：%@"), reason)
    }
  }
}

/// On-device Speech transcription for locally cached podcast enclosures.
/// Enforces `requiresOnDeviceRecognition = true` so audio never leaves the Mac.
enum RSSPodcastTranscriptionService {
  static func transcribeLocalAudio(
    at fileURL: URL,
    episodeTitle: String,
    locale: Locale = .current
  ) async throws -> RSSPodcastTranscriptResult {
    guard fileURL.isFileURL, FileManager.default.fileExists(atPath: fileURL.path) else {
      throw RSSPodcastTranscriptionError.localAudioRequired
    }

    let status = await requestAuthorizationStatus()
    guard status == .authorized else {
      throw RSSPodcastTranscriptionError.permissionDenied
    }

    if #available(macOS 26, *), SpeechTranscriber.isAvailable,
      let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale),
      await SpeechTranscriber.installedLocales.contains(supported)
    {
      return try await transcribeInstalledModel(
        fileURL, episodeTitle: episodeTitle, locale: supported)
    }

    guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
      throw RSSPodcastTranscriptionError.recognizerUnavailable
    }
    guard recognizer.supportsOnDeviceRecognition else {
      throw RSSPodcastTranscriptionError.onDeviceRecognitionUnsupported
    }

    let request = SFSpeechURLRecognitionRequest(url: fileURL)
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = false
    request.addsPunctuation = true

    let stateLock = OSAllocatedUnfairLock<(didResume: Bool, task: SFSpeechRecognitionTask?)>(
      initialState: (false, nil)
    )
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        // Capture `recognizer` strongly in the task callback so it stays alive until finished.
        let task = recognizer.recognitionTask(with: request) { result, error in
          _ = recognizer
          let shouldResume: Bool
          if let error {
            shouldResume = stateLock.withLock { state in
              guard !state.didResume else { return false }
              state.didResume = true
              return true
            }
            if shouldResume {
              continuation.resume(
                throwing: RSSPodcastTranscriptionError.transcriptionFailed(
                  error.localizedDescription
                )
              )
            }
            return
          }
          guard let result, result.isFinal else { return }
          shouldResume = stateLock.withLock { state in
            guard !state.didResume else { return false }
            state.didResume = true
            return true
          }
          guard shouldResume else { return }
          let grouped = groupSegments(result.bestTranscription.segments)
          let output = RSSPodcastTranscriptResult(
            episodeTitle: episodeTitle,
            localeIdentifier: locale.identifier,
            segments: grouped,
            fullText: result.bestTranscription.formattedString
          )
          continuation.resume(returning: output)
        }
        let cancelNow = stateLock.withLock { state -> Bool in
          state.task = task
          if Task.isCancelled, !state.didResume {
            state.didResume = true
            return true
          }
          return false
        }
        if cancelNow {
          task.cancel()
          continuation.resume(throwing: CancellationError())
        }
      }
    } onCancel: {
      let toCancel: SFSpeechRecognitionTask? = stateLock.withLock { state in
        guard !state.didResume else { return nil }
        return state.task
      }
      toCancel?.cancel()
    }
  }

  @available(macOS 26, *)
  private static func transcribeInstalledModel(
    _ file: URL, episodeTitle: String, locale: Locale
  ) async throws -> RSSPodcastTranscriptResult {
    let module = SpeechTranscriber(
      locale: locale, transcriptionOptions: [], reportingOptions: [],
      attributeOptions: [.audioTimeRange])
    let analyzer = SpeechAnalyzer(modules: [module])
    return try await withTaskCancellationHandler {
      do {
        try Task.checkCancellation()
        let audio = try AVAudioFile(forReading: file)
        try await analyzer.start(inputAudioFile: audio, finishAfterFile: true)
        var segments: [RSSPodcastTranscriptSegment] = []
        for try await result in module.results {
          try Task.checkCancellation()
          let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
          if !text.isEmpty {
            segments.append(
              .init(
                startSeconds: result.range.start.seconds,
                durationSeconds: result.range.duration.seconds, text: text))
          }
        }
        try Task.checkCancellation()
        guard !segments.isEmpty else { throw RSSPodcastTranscriptionError.recognizerUnavailable }
        return RSSPodcastTranscriptResult(
          episodeTitle: episodeTitle, localeIdentifier: locale.identifier,
          segments: segments, fullText: segments.map(\.text).joined(separator: "\n"))
      } catch {
        try Task.checkCancellation()
        if let issue = error as? RSSPodcastTranscriptionError { throw issue }
        throw RSSPodcastTranscriptionError.transcriptionFailed(error.localizedDescription)
      }
    } onCancel: {
      Task { await analyzer.cancelAndFinishNow() }
    }
  }

  /// Groups word-level speech segments into sentence/time-window blocks for readable quoting.
  static func groupSegments(
    _ rawSegments: [SFTranscriptionSegment],
    windowSeconds: TimeInterval = 20
  ) -> [RSSPodcastTranscriptSegment] {
    groupRawTriples(
      rawSegments.map { ($0.timestamp, $0.duration, $0.substring) },
      windowSeconds: windowSeconds
    )
  }

  static func groupRawTriples(
    _ raw: [(start: TimeInterval, duration: TimeInterval, text: String)],
    windowSeconds: TimeInterval = 20
  ) -> [RSSPodcastTranscriptSegment] {
    var output: [RSSPodcastTranscriptSegment] = []
    var currentStart: TimeInterval?
    var currentEnd: TimeInterval = 0
    var parts: [String] = []

    func flush() {
      guard let start = currentStart, !parts.isEmpty else { return }
      let joined = parts.joined(separator: " ")
        .replacingOccurrences(of: " ,", with: ",")
        .replacingOccurrences(of: " .", with: ".")
      output.append(
        RSSPodcastTranscriptSegment(
          startSeconds: start,
          durationSeconds: max(0, currentEnd - start),
          text: joined
        )
      )
      currentStart = nil
      currentEnd = 0
      parts.removeAll(keepingCapacity: true)
    }

    for entry in raw {
      let token = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !token.isEmpty else { continue }
      if let start = currentStart, entry.start - start >= windowSeconds {
        flush()
      }
      if currentStart == nil { currentStart = entry.start }
      currentEnd = max(currentEnd, entry.start + entry.duration)
      parts.append(token)
    }
    flush()
    return output
  }

  private static func requestAuthorizationStatus() async -> SFSpeechRecognizerAuthorizationStatus {
    let existing = SFSpeechRecognizer.authorizationStatus()
    if existing != .notDetermined { return existing }
    return await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { status in
        continuation.resume(returning: status)
      }
    }
  }
}
