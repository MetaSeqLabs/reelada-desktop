// SPDX-License-Identifier: Apache-2.0
import Foundation

public struct DownloadDestination: Codable, Identifiable, Equatable, Sendable {
  public let id: UUID
  public var name: String
  public var directoryURL: URL
  public var isBuiltIn: Bool

  public init(
    id: UUID = UUID(),
    name: String,
    directoryURL: URL,
    isBuiltIn: Bool = false
  ) {
    self.id = id
    self.name = name
    self.directoryURL = directoryURL.standardizedFileURL
    self.isBuiltIn = isBuiltIn
  }
}
