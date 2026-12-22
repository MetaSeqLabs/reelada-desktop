// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A browser cookie sent only by an authorized account controller over LAN TLS.
/// The Node retains these in memory for a short period and never persists them.
public struct NodeBrowserSessionCookie: Codable, Equatable, Sendable {
  public let domain: String
  public let name: String
  public let value: String
  public let path: String?
  public let secure: Bool?
  public let expirationDate: Double?

  public init(domain: String, name: String, value: String, path: String?, secure: Bool?, expirationDate: Double?) {
    self.domain = domain
    self.name = name
    self.value = value
    self.path = path
    self.secure = secure
    self.expirationDate = expirationDate
  }
}

public enum NodeBrowserSessionError: Error, Equatable, Sendable {
  case emptyCookieSet
  case unsupportedDomain
  case invalidCookie
}

public struct NodeBrowserSessionPayload: Codable, Equatable, Sendable {
  public let cookies: [NodeBrowserSessionCookie]

  private enum CodingKeys: String, CodingKey { case cookies }

  public init(cookies: [NodeBrowserSessionCookie]) throws {
    guard !cookies.isEmpty else { throw NodeBrowserSessionError.emptyCookieSet }
    guard cookies.allSatisfy({ SessionValidation.isSupportedDomain($0.domain) }) else {
      throw NodeBrowserSessionError.unsupportedDomain
    }
    guard cookies.allSatisfy(SessionValidation.isValidCookie) else {
      throw NodeBrowserSessionError.invalidCookie
    }
    self.cookies = cookies
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(cookies: container.decode([NodeBrowserSessionCookie].self, forKey: .cookies))
  }
}
public protocol ScopedCookieFileProviding: Sendable {
  func cookieFileContents(for url: URL) -> Data?
}

private enum SessionValidation {
  public static func isSupportedDomain(_ rawDomain: String) -> Bool {
    guard isValidDomain(rawDomain) else { return false }
    let domain = normalizedDomain(rawDomain)
    return ["x.com", "twitter.com", "youtube.com", "youtu.be", "google.com", "instagram.com", "pornhub.com"]
      .contains { domain == $0 || domain.hasSuffix(".\($0)") }
  }

  fileprivate static func isValidCookie(_ cookie: NodeBrowserSessionCookie) -> Bool {
    isSupportedDomain(cookie.domain)
      && isValidCookieName(cookie.name)
      && isValidCookieValue(cookie.value)
      && cookie.path.map { $0.hasPrefix("/") && !containsControlCharacters($0) } != false
      && cookie.expirationDate.map {
        $0.isFinite && $0 >= 0 && $0 < Double(Int64.max)
      } != false
  }

  private static func normalizedDomain(_ rawDomain: String) -> String {
    rawDomain.lowercased().hasPrefix(".") ? String(rawDomain.dropFirst()) : rawDomain.lowercased()
  }

  private static func isValidDomain(_ rawDomain: String) -> Bool {
    let domain = rawDomain.hasPrefix(".") ? String(rawDomain.dropFirst()) : rawDomain
    guard !domain.isEmpty, !domain.hasPrefix("."), !domain.hasSuffix("."), domain.utf8.count <= 253 else {
      return false
    }
    return domain.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
      !label.isEmpty
        && label.utf8.count <= 63
        && label.first != "-"
        && label.last != "-"
        && label.utf8.allSatisfy { byte in
          (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 45
        }
    }
  }

  private static func isValidCookieName(_ name: String) -> Bool {
    let separators = Set("()<>@,;:\\\"/[]?={} ".utf8)
    return !name.isEmpty && name.utf8.allSatisfy { $0 >= 0x21 && $0 <= 0x7e && !separators.contains($0) }
  }

  private static func isValidCookieValue(_ value: String) -> Bool {
    let forbidden: Set<UInt8> = [0x22, 0x2c, 0x3b, 0x5c]
    return !value.isEmpty && value.utf8.allSatisfy { $0 >= 0x21 && $0 <= 0x7e && !forbidden.contains($0) }
  }

  private static func containsControlCharacters(_ value: String) -> Bool {
    value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f }
  }
}
