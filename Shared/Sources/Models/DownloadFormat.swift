// SPDX-License-Identifier: Apache-2.0
import Foundation

public struct DownloadFormat: Codable, Identifiable, Equatable, Sendable {
  public let id: String
  public var label: String
  public var fileExtension: String
  /// Exact or approximate byte count reported during inspection, if available.
  public var estimatedFileSize: Int64?
  /// Whether this format already contains an audio track. Older persisted
  /// tasks decode this as nil and retain the legacy video-plus-audio behavior.
  public var includesAudio: Bool?

  public init(
    id: String,
    label: String,
    fileExtension: String,
    includesAudio: Bool = false,
    estimatedFileSize: Int64? = nil
  ) {
    self.id = id
    self.label = label
    self.fileExtension = fileExtension
    self.includesAudio = includesAudio
    self.estimatedFileSize = estimatedFileSize
  }
}
