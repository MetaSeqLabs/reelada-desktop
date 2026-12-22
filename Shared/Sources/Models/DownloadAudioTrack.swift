// SPDX-License-Identifier: Apache-2.0
import Foundation

public struct DownloadAudioTrack: Codable, Identifiable, Equatable, Sendable {
  public let id: String
  public let languageCode: String
  public let isOriginal: Bool
}
