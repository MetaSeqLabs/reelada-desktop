// SPDX-License-Identifier: Apache-2.0
import Foundation

enum DownloadProgressParser {
  static func parse(_ line: String) -> DownloadProgress? {
    let plainLine = line.replacingOccurrences(
      of: "\u{001B}\\[[0-?]*[ -/]*[@-~]",
      with: "",
      options: .regularExpression
    )
    guard let marker = plainLine.range(of: "progress:") else { return nil }
    let values = plainLine[marker.upperBound...].split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
    guard values.count >= 3 else { return nil }
    // yt-dlp emits a separate 100% event for each subtitle before the media.
    // Never count these sidecars as completed audio/video streams.
    if values.count == 4 {
      let name = values[3].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let mediaName = name.hasSuffix(".part") ? String(name.dropLast(5)) : name
      if ["srt", "vtt", "ass", "ssa", "ttml", "json3", "srv1", "srv2", "srv3", "lrc", "sbv"]
        .contains((mediaName as NSString).pathExtension) { return nil }
    }
    let percentage = values[0].trimmingCharacters(in: .whitespacesAndNewlines)
    let number = firstDecimal(in: percentage)
    return DownloadProgress(
      fraction: number.map { min(max($0 / 100, 0), 1) },
      speed: clean(values[1]),
      eta: clean(values[2])
    )
  }

  private static func clean(_ value: Substring) -> String? {
    let result = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return result.isEmpty || result == "NA" || result.localizedCaseInsensitiveCompare("Unknown B/s") == .orderedSame ? nil : result
  }

  private static func firstDecimal(in value: String) -> Double? {
    let range = NSRange(value.startIndex..., in: value)
    let expression = try? NSRegularExpression(pattern: "[0-9]+(?:\\.[0-9]+)?")
    guard let match = expression?.firstMatch(in: value, range: range),
          let matchRange = Range(match.range, in: value) else { return nil }
    return Double(value[matchRange])
  }
}

/// yt-dlp reports progress per downloaded stream. Adaptive video downloads
/// commonly fetch video and audio separately, so expose one overall fraction
/// to the UI instead of reporting the video stream's 100% as task completion.
struct DownloadProgressComposer: Sendable {
  private let streamCount: Int
  private var completedStreamCount = 0
  private var currentStreamCompleted = false
  private(set) var isPostProcessing = false

  init(streamCount: Int) {
    self.streamCount = max(streamCount, 1)
  }

  mutating func beginPostProcessing() {
    isPostProcessing = true
  }

  mutating func combine(_ progress: DownloadProgress) -> DownloadProgress {
    guard !isPostProcessing else { return .init(isMerging: true) }
    guard let fraction = progress.fraction else { return progress }
    let boundedFraction = min(max(fraction, 0), 1)

    if boundedFraction < 1, currentStreamCompleted {
      currentStreamCompleted = false
    }

    let streamIndex = min(completedStreamCount, streamCount - 1)
    var combined = progress
    combined.fraction = min((Double(streamIndex) + boundedFraction) / Double(streamCount), 1)

    if boundedFraction >= 1, !currentStreamCompleted {
      completedStreamCount = min(completedStreamCount + 1, streamCount)
      currentStreamCompleted = true
    }
    return combined
  }
}
