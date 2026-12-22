// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct BridgeRequest: Codable, Equatable, Sendable {
  enum Action: String, Codable, Sendable {
    case download
    case locateAtPoint
  }

  struct ScreenPoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
  }

  let action: Action
  let sourceURL: URL?
  let pageURL: URL?
  let screenPoint: ScreenPoint?
  let commandID: UUID?

  init(
    action: Action,
    sourceURL: URL?,
    pageURL: URL?,
    screenPoint: ScreenPoint?,
    commandID: UUID? = nil
  ) {
    self.action = action
    self.sourceURL = sourceURL
    self.pageURL = pageURL
    self.screenPoint = screenPoint
    self.commandID = commandID
  }

  func validated() throws -> Self {
    switch action {
    case .download:
      guard let sourceURL else {
        throw BridgeRequestValidationError.missingOrInvalidSourceURL
      }
      guard !sourceURL.hasCredentials else {
        throw BridgeRequestValidationError.credentialBearingSourceURL
      }
      guard sourceURL.isHTTPSURL else {
        throw BridgeRequestValidationError.missingOrInvalidSourceURL
      }
      if let pageURL {
        guard !pageURL.hasCredentials else {
          throw BridgeRequestValidationError.credentialBearingPageURL
        }
        guard pageURL.isHTTPSURL else {
          throw BridgeRequestValidationError.invalidPageURL
        }
      }
      guard sourceURL.isSupportedPlatformURL || sourceURL.isAllowedDirectMediaURL(for: pageURL) else {
        throw BridgeRequestValidationError.unsupportedSourceURL
      }
      guard screenPoint == nil else {
        throw BridgeRequestValidationError.unexpectedScreenPoint
      }
    case .locateAtPoint:
      guard sourceURL == nil, pageURL == nil, commandID == nil else {
        throw BridgeRequestValidationError.unexpectedURL
      }
      guard let screenPoint, screenPoint.x.isFinite, screenPoint.y.isFinite else {
        throw BridgeRequestValidationError.missingOrInvalidScreenPoint
      }
    }

    return self
  }
}

enum BridgeRequestValidationError: Error, Equatable {
  case missingOrInvalidSourceURL
  case credentialBearingSourceURL
  case credentialBearingPageURL
  case unsupportedSourceURL
  case invalidPageURL
  case unexpectedScreenPoint
  case unexpectedURL
  case missingOrInvalidScreenPoint
}

private extension URL {
  static let supportedPlatformHosts = [
    "instagram.com",
    "twitter.com",
    "x.com",
    "youtube.com",
    "youtu.be",
    "pornhub.com",
  ]

  // These source suffixes are the direct video hosts emitted by the supported
  // sites' video elements. They are deliberately bound to the corresponding
  // supported page host; an arbitrary HTTPS source is never admitted by page
  // context alone.
  static let directMediaSourceRules = [
    (pageHosts: ["twitter.com", "x.com"], sourceHosts: ["video.twimg.com"]),
    (pageHosts: ["youtube.com", "youtu.be"], sourceHosts: ["googlevideo.com"]),
    (pageHosts: ["instagram.com"], sourceHosts: ["cdninstagram.com"]),
    (pageHosts: ["pornhub.com"], sourceHosts: ["phncdn.com"]),
  ]

  var isHTTPSURL: Bool {
    scheme?.caseInsensitiveCompare("https") == .orderedSame
      && host?.isEmpty == false
  }

  var hasCredentials: Bool {
    user?.isEmpty == false || password?.isEmpty == false
  }

  var isSupportedPlatformURL: Bool {
    guard let host = normalizedHost else { return false }
    return Self.matches(host, allowedHosts: Self.supportedPlatformHosts)
  }

  func isAllowedDirectMediaURL(for pageURL: URL?) -> Bool {
    guard let sourceHost = normalizedHost,
          let pageHost = pageURL?.normalizedHost else { return false }
    return Self.directMediaSourceRules.contains { rule in
      Self.matches(pageHost, allowedHosts: rule.pageHosts)
        && Self.matches(sourceHost, allowedHosts: rule.sourceHosts)
    }
  }

  private var normalizedHost: String? {
    host?.lowercased()
  }

  private static func matches(_ host: String, allowedHosts: [String]) -> Bool {
    allowedHosts.contains { allowedHost in
      host == allowedHost || host.hasSuffix(".\(allowedHost)")
    }
  }
}
