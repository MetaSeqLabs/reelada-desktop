// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum NodeProtocolValidationError: Error, Equatable, Sendable {
  case unsupportedSourceURL
  case invalidDestinationName
  case invalidDirectoryName
}

/// A Node-owned download destination safe to show to an authorized account controller.
/// It deliberately contains no local filesystem path.
public struct NodeDestination: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public let name: String

  public init(id: UUID, name: String) {
    self.id = id
    self.name = name
  }
}

public struct CreateNodeDestinationRequest: Codable, Equatable, Sendable {
  public let name: String

  public init(name: String) throws {
    let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalized.isEmpty,
          normalized.count <= 80,
          !normalized.contains("/"),
          !normalized.contains("\\"),
          normalized != ".", normalized != ".." else {
      throw NodeProtocolValidationError.invalidDestinationName
    }
    self.name = normalized
  }
}

/// An opaque, Node-owned directory identifier and a display label. The ID is
/// meaningful only to its Node; it is deliberately not a filesystem path.
public struct NodeDirectoryEntry: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public let name: String
  public let parentID: UUID?
  public let isDirectory: Bool

  public init(id: UUID, name: String, parentID: UUID?, isDirectory: Bool = true) {
    self.id = id
    self.name = name
    self.parentID = parentID
    self.isDirectory = isDirectory
  }
}

public struct NodeDirectoryListing: Codable, Equatable, Sendable {
  public let parentID: UUID?
  public let entries: [NodeDirectoryEntry]

  public init(parentID: UUID?, entries: [NodeDirectoryEntry]) {
    self.parentID = parentID
    self.entries = entries
  }
}

public struct CreateNodeDirectoryRequest: Codable, Equatable, Sendable {
  public let parentID: UUID
  public let name: String

  public init(parentID: UUID, name: String) throws {
    let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalized.isEmpty,
          normalized.count <= 80,
          !normalized.contains("/"),
          !normalized.contains("\\"),
          normalized != ".", normalized != ".." else {
      throw NodeProtocolValidationError.invalidDirectoryName
    }
    self.parentID = parentID
    self.name = normalized
  }
}

public struct RegisterNodeDestinationRequest: Codable, Equatable, Sendable {
  public let directoryID: UUID

  public init(directoryID: UUID) {
    self.directoryID = directoryID
  }
}

/// A compact status response for a direct peer Node. Task lists are requested through
/// their dedicated endpoint and are deliberately not embedded here.
public struct NodeStatusResponse: Codable, Equatable, Sendable {
  public let descriptor: NodeDescriptor
  /// Identifier of the Node-local default destination. This is intentionally
  /// opaque to clients: no local path or volume metadata leaves the Node.
  public let defaultDestinationID: UUID?
  /// The Node's user-configured SMB mapping for outputs relative to its shared
  /// local download root. It contains no local filesystem path or credentials.
  public let smbShareRootURL: URL?
  /// Node-owned destinations. Only opaque identifiers and display names are
  /// shared; local Node paths never leave the Node.
  public let destinations: [NodeDestination]
  /// Safe, non-sensitive authorization state for supported sites.
  public let siteAuthorizations: [NodeSiteAuthorizationStatus]
  public let websiteAuthorizationSummaries: [WebsiteAuthorizationSummary]?

  private struct WebsiteRow: Decodable {
    let value: WebsiteAuthorizationSummary?
    init(from decoder: Decoder) throws {
      value = try? WebsiteAuthorizationSummary(from: decoder)
    }
  }

  public init(
    descriptor: NodeDescriptor,
    defaultDestinationID: UUID? = nil,
    smbShareRootURL: URL? = nil,
    destinations: [NodeDestination] = [],
    siteAuthorizations: [NodeSiteAuthorizationStatus] = [],
    websiteAuthorizationSummaries: [WebsiteAuthorizationSummary]? = nil
  ) {
    self.descriptor = descriptor
    self.defaultDestinationID = defaultDestinationID
    self.smbShareRootURL = smbShareRootURL
    self.destinations = destinations
    self.siteAuthorizations = siteAuthorizations
    self.websiteAuthorizationSummaries = websiteAuthorizationSummaries
  }

  private enum CodingKeys: String, CodingKey {
    case descriptor
    case defaultDestinationID
    case smbShareRootURL
    case destinations
    case siteAuthorizations
    case websiteAuthorizationSummaries
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      descriptor: try container.decode(NodeDescriptor.self, forKey: .descriptor),
      defaultDestinationID: try container.decodeIfPresent(UUID.self, forKey: .defaultDestinationID),
      smbShareRootURL: try container.decodeIfPresent(URL.self, forKey: .smbShareRootURL),
      destinations: try container.decodeIfPresent([NodeDestination].self, forKey: .destinations) ?? [],
      siteAuthorizations: try container.decodeIfPresent([NodeSiteAuthorizationStatus].self, forKey: .siteAuthorizations) ?? [],
      websiteAuthorizationSummaries: try container.decodeIfPresent([WebsiteRow].self, forKey: .websiteAuthorizationSummaries)?.compactMap(\.value)
    )
  }
}

/// The safe, client-visible representation of a task owned by a LAN Node.
///
/// Do not add local destination URLs, output URLs, cookie state, credentials,
/// or account metadata to this wire type.
public struct NodeTaskSnapshot: Codable, Equatable, Identifiable, Sendable {
  public let thumbnailURL: URL?
  public var mountedShare: MountedShareHint?
  public let id: UUID
  public let sourceURL: URL?
  public let state: DownloadTaskState
  public let title: String?
  public let selectedFormatID: String?
  public let progress: Double?
  public let downloadSpeed: String?
  public let failureMessage: String?
  public let outputRelativePath: String?
  /// Opaque Node-local destination identity, used only to group remote tasks
  /// on a controller. It is never a filesystem URL.
  public let destinationID: UUID?
  public let outputMode: DownloadOutputMode
  public let audioOutputFormat: AudioOutputFormat
  public let availableFormats: [DownloadFormat]
  public let selectedAudioTrackID: String?
  public let audioNotice: AudioNotice?
  public let availableAudioTracks: [DownloadAudioTrack]
  public let selectedSubtitleIDs: [String]
  public let availableSubtitles: [DownloadSubtitle]
  public let subtitleOutput: SubtitleOutput

  public init(
    id: UUID,
    sourceURL: URL?,
    state: DownloadTaskState,
    title: String?,
    thumbnailURL: URL? = nil,
    selectedFormatID: String?,
    progress: Double?,
    downloadSpeed: String?,
    failureMessage: String?,
    outputRelativePath: String?,
    destinationID: UUID? = nil,
    outputMode: DownloadOutputMode = .mergedVideo,
    audioOutputFormat: AudioOutputFormat = .original,
    availableFormats: [DownloadFormat] = [],
    selectedAudioTrackID: String? = nil,
    audioNotice: AudioNotice? = nil,
    availableAudioTracks: [DownloadAudioTrack] = [],
    selectedSubtitleIDs: [String] = [],
    availableSubtitles: [DownloadSubtitle] = [],
    subtitleOutput: SubtitleOutput = .embedded
  ) {
    self.id = id
    self.sourceURL = Self.safeRemoteSourceURL(sourceURL)
    self.thumbnailURL = Self.artwork(thumbnailURL, for: self.sourceURL)
    self.state = state
    self.title = title
    self.selectedFormatID = selectedFormatID
    self.progress = progress
    self.downloadSpeed = downloadSpeed
    self.failureMessage = failureMessage
    self.outputRelativePath = outputRelativePath
    self.destinationID = destinationID
    self.outputMode = outputMode
    self.audioOutputFormat = audioOutputFormat
    self.availableFormats = availableFormats
    self.selectedAudioTrackID = selectedAudioTrackID
    self.audioNotice = audioNotice
    self.availableAudioTracks = availableAudioTracks
    self.selectedSubtitleIDs = selectedSubtitleIDs
    self.availableSubtitles = availableSubtitles
    self.subtitleOutput = subtitleOutput
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decode(UUID.self, forKey: .id),
      sourceURL: try container.decodeIfPresent(URL.self, forKey: .sourceURL),
      state: try container.decode(DownloadTaskState.self, forKey: .state),
      title: try container.decodeIfPresent(String.self, forKey: .title),
      thumbnailURL: try? container.decode(URL.self, forKey: .thumbnailURL),
      selectedFormatID: try container.decodeIfPresent(String.self, forKey: .selectedFormatID),
      progress: try container.decodeIfPresent(Double.self, forKey: .progress),
      downloadSpeed: try container.decodeIfPresent(String.self, forKey: .downloadSpeed),
      failureMessage: try container.decodeIfPresent(String.self, forKey: .failureMessage),
      outputRelativePath: try container.decodeIfPresent(String.self, forKey: .outputRelativePath),
      destinationID: try container.decodeIfPresent(UUID.self, forKey: .destinationID),
      outputMode: try container.decodeIfPresent(DownloadOutputMode.self, forKey: .outputMode) ?? .mergedVideo,
      // Older Nodes did not publish an audio container choice. Preserve their
      // original-stream behavior when they send a legacy snapshot.
      audioOutputFormat: try container.decodeIfPresent(AudioOutputFormat.self, forKey: .audioOutputFormat) ?? .original,
      availableFormats: try container.decodeIfPresent([DownloadFormat].self, forKey: .availableFormats) ?? [],
      selectedAudioTrackID: try container.decodeIfPresent(String.self, forKey: .selectedAudioTrackID),
      audioNotice: try container.decodeIfPresent(AudioNotice.self, forKey: .audioNotice),
      availableAudioTracks: try container.decodeIfPresent([DownloadAudioTrack].self, forKey: .availableAudioTracks) ?? [],
      selectedSubtitleIDs: try container.decodeIfPresent([String].self, forKey: .selectedSubtitleIDs) ?? [],
      availableSubtitles: try container.decodeIfPresent([DownloadSubtitle].self, forKey: .availableSubtitles) ?? [],
      subtitleOutput: try container.decodeIfPresent(SubtitleOutput.self, forKey: .subtitleOutput) ?? .embedded
    )
    mountedShare = try container.decodeIfPresent(MountedShareHint.self, forKey: .mountedShare)
  }

  // Keep CDN signatures intact, but never accept arbitrary network targets
  // or unrelated query parameters from a peer. Also runs on wire decode.
  private static func artwork(_ url: URL?, for source: URL?) -> URL? {
    guard let url, url.absoluteString.utf8.count <= 2048,
          let site = source?.host?.lowercased(), let host = url.host?.lowercased(),
          url.scheme == "https", url.user == nil, url.password == nil,
          url.port == nil, url.fragment == nil,
          let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    func matches(_ name: String, _ domain: String) -> Bool {
      name == domain || name.hasSuffix("." + domain)
    }
    let allowed: Set<String>
    if matches(site, "instagram.com") && (matches(host, "cdninstagram.com") || matches(host, "fbcdn.net")) {
      allowed = ["stp", "ig_cache_key", "ccb", "oh", "oe", "efg", "edm", "se", "bytestart", "byteend"]
      return (parts.queryItems ?? []).allSatisfy { allowed.contains($0.name) || $0.name.hasPrefix("_nc_") } ? url : nil
    } else if (matches(site, "x.com") || matches(site, "twitter.com")) && host == "pbs.twimg.com" {
      allowed = ["format", "name"]
    } else if matches(site, "pornhub.com") && matches(host, "phncdn.com") {
      allowed = []
    } else { return nil }
    return (parts.queryItems ?? []).allSatisfy { allowed.contains($0.name) } ? url : nil
  }

  private static func safeRemoteSourceURL(_ url: URL?) -> URL? {
    guard let url,
          let scheme = url.scheme?.lowercased(),
          ["http", "https"].contains(scheme),
          url.host != nil else {
      return nil
    }
    return url
  }
}

/// A complete editable task configuration. It contains only selection IDs and
/// presentation metadata already safe to mirror to an authorized account controller.
public struct NodeTaskConfiguration: Codable, Equatable, Sendable {
  public var outputMode: DownloadOutputMode
  public var audioOutputFormat: AudioOutputFormat
  public var selectedFormatID: String?
  public var selectedAudioTrackID: String?
  public var selectedSubtitleIDs: [String]
  public var subtitleOutput: SubtitleOutput

  public init(
    outputMode: DownloadOutputMode = .mergedVideo,
    audioOutputFormat: AudioOutputFormat = .original,
    selectedFormatID: String? = nil,
    selectedAudioTrackID: String? = nil,
    selectedSubtitleIDs: [String] = [],
    subtitleOutput: SubtitleOutput = .embedded
  ) {
    self.outputMode = outputMode
    self.audioOutputFormat = audioOutputFormat
    self.selectedFormatID = selectedFormatID
    self.selectedAudioTrackID = selectedAudioTrackID
    self.selectedSubtitleIDs = selectedSubtitleIDs
    self.subtitleOutput = subtitleOutput
  }
}

/// Options supplied when an authorized peer asks a Node to create a task.
public struct CreateNodeTaskRequest: Codable, Equatable, Sendable {
  public let sourceURL: URL
  public let destinationID: UUID
  public let outputMode: DownloadOutputMode
  public let audioOutputFormat: AudioOutputFormat
  public let selectedFormatID: String?
  public let selectedAudioTrackID: String?
  public let selectedSubtitleIDs: [String]
  public let subtitleOutput: SubtitleOutput

  public init(
    sourceURL: URL,
    destinationID: UUID,
    outputMode: DownloadOutputMode,
    audioOutputFormat: AudioOutputFormat = .original,
    selectedFormatID: String?,
    selectedAudioTrackID: String?,
    selectedSubtitleIDs: [String],
    subtitleOutput: SubtitleOutput = .embedded
  ) throws {
    guard Self.isRemoteSourceURL(sourceURL) else {
      throw NodeProtocolValidationError.unsupportedSourceURL
    }
    self.sourceURL = sourceURL
    self.destinationID = destinationID
    self.outputMode = outputMode
    self.audioOutputFormat = audioOutputFormat
    self.selectedFormatID = selectedFormatID
    self.selectedAudioTrackID = selectedAudioTrackID
    self.selectedSubtitleIDs = selectedSubtitleIDs
    self.subtitleOutput = subtitleOutput
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      sourceURL: container.decode(URL.self, forKey: .sourceURL),
      destinationID: container.decode(UUID.self, forKey: .destinationID),
      outputMode: container.decode(DownloadOutputMode.self, forKey: .outputMode),
      audioOutputFormat: container.decodeIfPresent(AudioOutputFormat.self, forKey: .audioOutputFormat) ?? .original,
      selectedFormatID: container.decodeIfPresent(String.self, forKey: .selectedFormatID),
      selectedAudioTrackID: container.decodeIfPresent(String.self, forKey: .selectedAudioTrackID),
      selectedSubtitleIDs: container.decode([String].self, forKey: .selectedSubtitleIDs),
      // Older v1 Desktop clients did not include this value. Treat that
      // payload as the original embedded-subtitle default.
      subtitleOutput: container.decodeIfPresent(SubtitleOutput.self, forKey: .subtitleOutput) ?? .embedded
    )
  }

  private static func isRemoteSourceURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(),
          ["http", "https"].contains(scheme),
          url.host != nil else {
      return false
    }
    return true
  }
}

/// The only task-control commands accepted by direct peer RPC.
public enum NodeTaskAction: String, Codable, Equatable, Sendable {
  case start
  case cancel
  case retry
  case deleteRecord
}

public struct NodeTaskActionRequest: Codable, Equatable, Sendable {
  public let action: NodeTaskAction

  public init(action: NodeTaskAction) {
    self.action = action
  }
}
