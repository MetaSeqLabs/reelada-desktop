// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Builds the restricted task representation that may leave a LAN Node.
public enum NodeTaskProjection {
  public static func snapshot(
    from task: DownloadTask,
    progress: Double? = nil,
    shareRoot: URL?,
    destinationID: UUID? = nil
  ) -> NodeTaskSnapshot {
    // Only editable tasks need the full catalog. A single active download
    // may otherwise resend hundreds of subtitles on every progress tick.
    let compact = task.state.isTerminal || task.state == .downloading || task.state == .merging
    return NodeTaskSnapshot(
      id: task.id,
      sourceURL: task.sourceURL,
      state: task.state,
      title: task.title,
      thumbnailURL: task.thumbnailURL,
      selectedFormatID: task.selectedFormatID,
      progress: progress,
      downloadSpeed: task.downloadSpeed,
      failureMessage: redactedFailureMessage(task.failureMessage),
      outputRelativePath: safeRelativePath(for: task.targetPath, shareRoot: shareRoot),
      destinationID: destinationID,
      outputMode: task.outputMode,
      audioOutputFormat: task.audioOutputFormat,
      availableFormats: compact ? task.selectedFormat.map { [$0] } ?? [] : task.availableFormats,
      selectedAudioTrackID: task.selectedAudioTrackID,
      audioNotice: task.audioNotice,
      availableAudioTracks: compact ? task.selectedAudioTrack.map { [$0] } ?? [] : task.availableAudioTracks,
      selectedSubtitleIDs: task.selectedSubtitleIDs,
      availableSubtitles: compact ? task.selectedSubtitles : task.availableSubtitles,
      subtitleOutput: task.subtitleOutput
    )
  }

  private static func redactedFailureMessage(_ message: String?) -> String? {
    guard let message else { return nil }
    let publicURLPattern = #"(?i:https?://[^\s\"'<>]+)"#
    guard let publicURLExpression = try? NSRegularExpression(pattern: publicURLPattern) else {
      return redactLocalPaths(in: message)
    }
    let messageRange = NSRange(message.startIndex..., in: message)
    let matches = publicURLExpression.matches(in: message, range: messageRange)
    guard !matches.isEmpty else { return redactLocalPaths(in: message) }

    let string = message as NSString
    var result = ""
    var cursor = 0
    for match in matches {
      let prefixRange = NSRange(location: cursor, length: match.range.location - cursor)
      result += redactLocalPaths(in: string.substring(with: prefixRange))
      result += string.substring(with: match.range)
      cursor = NSMaxRange(match.range)
    }
    result += redactLocalPaths(in: string.substring(from: cursor))
    return result
  }

  private static func redactLocalPaths(in text: String) -> String {
    // Local paths may contain spaces. Public HTTP(S) URLs are split out by the
    // caller before this expression runs so their path components stay intact.
    let absolutePathPattern = #"(?i:file:(?://[^/\r\n\"'<>]*)?/(?:[^\r\n\"'<>]+))|(?<![A-Za-z0-9:/])/{1,}(?:[^\r\n\"'<>]+)"#
    guard let expression = try? NSRegularExpression(pattern: absolutePathPattern) else { return text }
    return expression.stringByReplacingMatches(
      in: text,
      range: NSRange(text.startIndex..., in: text),
      withTemplate: "[local path]"
    )
  }

  private static func safeRelativePath(for outputURL: URL?, shareRoot: URL?) -> String? {
    guard let outputURL, let shareRoot, outputURL.isFileURL, shareRoot.isFileURL else {
      return nil
    }

    let standardizedOutput = outputURL.standardizedFileURL
    let standardizedShareRoot = shareRoot.standardizedFileURL
    let rootComponents = standardizedShareRoot.pathComponents
    let outputComponents = standardizedOutput.pathComponents

    guard outputComponents.count > rootComponents.count,
          outputComponents.starts(with: rootComponents) else {
      return nil
    }

    let relativeComponents = outputComponents.dropFirst(rootComponents.count)
    guard relativeComponents.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
      return nil
    }
    return relativeComponents.joined(separator: "/")
  }
}
