// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A supported site whose authorization may be provided by a Node-local browser.
public enum ClipRaySite: String, Codable, CaseIterable, Sendable {
  case youTube
}

/// The source of authorization used by a Node for a site.
public enum NodeSiteAuthorizationPolicy: String, Codable, Sendable {
  case nodeBrowser
  case connectedClientSession
}

/// The current, safe-to-share authorization state for a site.
///
/// This type intentionally contains no cookies, session tokens, credentials, or
/// account identity.
public enum NodeSiteAuthorizationState: String, Codable, Sendable {
  case unknown
  case ready
  case needsBrowserLogin
  case expired
  case browserUnavailable
}

/// A compact authorization status that can cross the Node/controller boundary.
public struct NodeSiteAuthorizationStatus: Codable, Equatable, Sendable {
  public let site: ClipRaySite
  public let policy: NodeSiteAuthorizationPolicy
  public let state: NodeSiteAuthorizationState
  public let checkedAt: Date?
  /// Optional to preserve compatibility with older Node/controller pairs.
  public let verificationRequired: Bool?

  public init(
    site: ClipRaySite,
    policy: NodeSiteAuthorizationPolicy,
    state: NodeSiteAuthorizationState,
    checkedAt: Date?,
    verificationRequired: Bool? = nil
  ) {
    self.site = site
    self.policy = policy
    self.state = state
    self.checkedAt = checkedAt
    self.verificationRequired = verificationRequired
  }
}

/// Provides safe site authorization statuses without exposing session contents.
public protocol NodeSiteAuthorizationStatusProviding: Sendable {
  func authorizationStatuses() async -> [NodeSiteAuthorizationStatus]
}
