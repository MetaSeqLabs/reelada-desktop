// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum DownloadOutputMode: String, Codable, CaseIterable, Identifiable, Sendable {
  case mergedVideo
  case separateStreams
  case audioOnly

  public var id: Self { self }
}

public enum AudioOutputFormat: String, Codable, CaseIterable, Identifiable, Sendable {
  case original
  case m4a
  case mp3
  case flac

  public var id: Self { self }
}
