// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Public, non-sensitive metadata that identifies a ClipRay Node on the LAN.
///
/// This type intentionally excludes connection credentials, local share paths,
/// browser state, and account information.
public struct NodeDescriptor: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public let name: String
  public let version: String
  public let apiVersion: String

  public init(
    id: UUID,
    name: String,
    version: String,
    apiVersion: String = "v1"
  ) {
    self.id = id
    self.name = name
    self.version = version
    self.apiVersion = apiVersion
  }
}
