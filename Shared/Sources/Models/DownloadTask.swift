// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum DownloadTaskState: String, Codable, Sendable {
  case queued
  case inspecting
  case ready
  case downloading
  case merging
  case completed
  case failed
  case cancelled
}

public struct DownloadInspection: Equatable, Sendable {
  public var title: String
  var formats: [DownloadFormat]
  public var thumbnailURL: URL? = nil
  var subtitles: [DownloadSubtitle] = []
  var audioTracks: [DownloadAudioTrack] = []
  public var audioNotice: AudioNotice? = nil
}

public struct DownloadResult: Equatable, Sendable {
  var outputURL: URL?
}

public extension URL {
  var isInstagramPage: Bool {
    guard scheme == "https", let host = host?.lowercased() else { return false }
    return host == "instagram.com" || host.hasSuffix(".instagram.com")
  }
}

public struct DownloadTask: Codable, Identifiable, Equatable, Sendable {
  // Controller display only; deliberately absent from CodingKeys.
  public var previewShare: MountedShareHint? = nil
  public var finderDestination: URL? { targetPath ?? destinationURL }
  public let id: UUID
  public var sourceURL: URL
  public var state: DownloadTaskState
  // nil means a queued link still needs inspection, not permission to download.
  var downloadOrder: Int?
  public var title: String?
  public var thumbnailURL: URL?
  public var availableFormats: [DownloadFormat]
  public var selectedFormatID: String?
  public var audioNotice: AudioNotice? = nil
  public var availableAudioTracks: [DownloadAudioTrack]
  public var selectedAudioTrackID: String?
  public var availableSubtitles: [DownloadSubtitle]
  public var selectedSubtitleID: String?
  public var selectedSubtitleIDs: [String]
  public var subtitleOutput: SubtitleOutput
  public var canStartMedia: Bool { state == .ready && !(outputMode == .audioOnly && audioNotice != nil) }
  public var outputMode: DownloadOutputMode
  public var audioOutputFormat: AudioOutputFormat
  public var destinationURL: URL?
  public var targetPath: URL?
  public var failureMessage: String?
  public var downloadSpeed: String?
  public var estimatedTimeRemaining: String?
  public var completedAt: Date?

  public init(
    id: UUID = UUID(),
    sourceURL: URL,
    state: DownloadTaskState = .queued,
    title: String? = nil,
    thumbnailURL: URL? = nil,
    availableFormats: [DownloadFormat] = [],
    selectedFormatID: String? = nil,
    availableAudioTracks: [DownloadAudioTrack] = [],
    selectedAudioTrackID: String? = nil,
    availableSubtitles: [DownloadSubtitle] = [],
    selectedSubtitleID: String? = nil,
    selectedSubtitleIDs: [String]? = nil,
    subtitleOutput: SubtitleOutput = .embedded,
    outputMode: DownloadOutputMode = .mergedVideo,
    audioOutputFormat: AudioOutputFormat = .original,
    destinationURL: URL? = nil,
    targetPath: URL? = nil,
    failureMessage: String? = nil,
    downloadSpeed: String? = nil,
    estimatedTimeRemaining: String? = nil,
    completedAt: Date? = nil
  ) {
    self.id = id
    self.sourceURL = sourceURL
    self.state = state
    self.title = title
    self.thumbnailURL = thumbnailURL
    self.availableFormats = availableFormats
    self.selectedFormatID = selectedFormatID
    self.availableAudioTracks = availableAudioTracks
    self.selectedAudioTrackID = selectedAudioTrackID
    self.availableSubtitles = availableSubtitles
    self.selectedSubtitleIDs = selectedSubtitleIDs ?? selectedSubtitleID.map { [$0] } ?? []
    self.selectedSubtitleID = selectedSubtitleID ?? self.selectedSubtitleIDs.first
    self.subtitleOutput = subtitleOutput
    self.outputMode = outputMode
    self.audioOutputFormat = audioOutputFormat
    self.destinationURL = destinationURL?.standardizedFileURL
    self.targetPath = targetPath
    self.failureMessage = failureMessage
    self.downloadSpeed = downloadSpeed
    self.estimatedTimeRemaining = estimatedTimeRemaining
    self.completedAt = completedAt
  }

  public var selectedFormat: DownloadFormat? {
    availableFormats.first { $0.id == selectedFormatID }
  }

  public var selectedAudioTrack: DownloadAudioTrack? {
    availableAudioTracks.first { $0.id == selectedAudioTrackID }
  }

  public var shouldShowAudioTrackControl: Bool {
    !availableAudioTracks.isEmpty
  }

  public var selectedSubtitle: DownloadSubtitle? {
    selectedSubtitles.first
  }

  public var selectedSubtitles: [DownloadSubtitle] {
    availableSubtitles.filter { selectedSubtitleIDs.contains($0.id) }
  }

  private enum CodingKeys: String, CodingKey {
    case audioNotice, downloadOrder
    case id, sourceURL, state, title, thumbnailURL, availableFormats, selectedFormatID, availableAudioTracks, selectedAudioTrackID, availableSubtitles, selectedSubtitleID, selectedSubtitleIDs, subtitleOutput, outputMode, audioOutputFormat, destinationURL, targetPath
    case failureMessage, downloadSpeed, estimatedTimeRemaining, completedAt
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    audioNotice = try container.decodeIfPresent(AudioNotice.self, forKey: .audioNotice)
    id = try container.decode(UUID.self, forKey: .id)
    sourceURL = try container.decode(URL.self, forKey: .sourceURL)
    state = try container.decode(DownloadTaskState.self, forKey: .state)
    downloadOrder = try container.decodeIfPresent(Int.self, forKey: .downloadOrder)
    title = try container.decodeIfPresent(String.self, forKey: .title)
    thumbnailURL = try container.decodeIfPresent(URL.self, forKey: .thumbnailURL)
    availableFormats = try container.decodeIfPresent([DownloadFormat].self, forKey: .availableFormats) ?? []
    selectedFormatID = try container.decodeIfPresent(String.self, forKey: .selectedFormatID)
    availableAudioTracks = try container.decodeIfPresent([DownloadAudioTrack].self, forKey: .availableAudioTracks) ?? []
    selectedAudioTrackID = try container.decodeIfPresent(String.self, forKey: .selectedAudioTrackID)
    availableSubtitles = try container.decodeIfPresent([DownloadSubtitle].self, forKey: .availableSubtitles) ?? []
    selectedSubtitleID = try container.decodeIfPresent(String.self, forKey: .selectedSubtitleID)
    selectedSubtitleIDs = try container.decodeIfPresent([String].self, forKey: .selectedSubtitleIDs) ?? selectedSubtitleID.map { [$0] } ?? []
    subtitleOutput = try container.decodeIfPresent(SubtitleOutput.self, forKey: .subtitleOutput) ?? .embedded
    outputMode = try container.decodeIfPresent(DownloadOutputMode.self, forKey: .outputMode) ?? .mergedVideo
    audioOutputFormat = try container.decodeIfPresent(AudioOutputFormat.self, forKey: .audioOutputFormat) ?? .original
    destinationURL = try container.decodeIfPresent(URL.self, forKey: .destinationURL)?.standardizedFileURL
    targetPath = try container.decodeIfPresent(URL.self, forKey: .targetPath)
    failureMessage = try container.decodeIfPresent(String.self, forKey: .failureMessage)
    downloadSpeed = try container.decodeIfPresent(String.self, forKey: .downloadSpeed)
    estimatedTimeRemaining = try container.decodeIfPresent(String.self, forKey: .estimatedTimeRemaining)
    completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
  }
}
