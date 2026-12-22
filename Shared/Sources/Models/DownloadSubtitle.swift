// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum SubtitleOutput: String, Codable, CaseIterable, Sendable {
  case embedded
  case externalSRT
}

public struct DownloadSubtitle: Codable, Identifiable, Equatable, Sendable {
  public let id: String
  public let languageCode: String
  public var label: String
  public var isAutomatic: Bool
}
