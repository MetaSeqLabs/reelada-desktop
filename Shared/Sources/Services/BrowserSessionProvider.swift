// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Sources browser session material without exposing its storage mechanism to
/// the peer transport. Implementations must keep the returned values in RAM.
public protocol BrowserSessionProviding: Sendable {
  func snapshot(domains: Set<String>, now: Date) async throws -> BrowserSessionSnapshot
}

public struct BrowserSessionSnapshot: Codable, Equatable, Sendable {
  public let cookies: [NodeBrowserSessionCookie]
  public let source: String
  public let capturedAt: Date

  public init(cookies: [NodeBrowserSessionCookie], source: String, capturedAt: Date = .now) throws {
    self.cookies = cookies
    self.source = source
    self.capturedAt = capturedAt
    _ = try NodeBrowserSessionPayload(cookies: cookies)
  }

  public func filtered(to domains: Set<String>) throws -> BrowserSessionSnapshot {
    let normalized = Set(domains.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
    let filteredCookies = cookies.filter { cookie in
      let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
      return normalized.contains { domain == $0 || domain.hasSuffix(".\($0)") }
    }
    return try BrowserSessionSnapshot(cookies: filteredCookies, source: source, capturedAt: capturedAt)
  }
}

public enum BrowserSessionProviderError: Error, Equatable, Sendable {
  case emptySnapshot
  case unsupportedSource
  case consentRequired
  case unavailable
  case timedOut
}

extension BrowserSessionProviderError: LocalizedError {
  public var errorDescription: String? {
    switch self {
    case .emptySnapshot:
      return "No usable browser session was found for this site."
    case .unsupportedSource:
      return "The selected browser is not supported for session sharing."
    case .consentRequired:
      return "Browser session sharing requires your authorization."
    case .unavailable:
      return "The browser session bridge is unavailable."
    case .timedOut:
      return "Reading the browser session took too long. Please close any browser security prompt and try again."
    }
  }
}
