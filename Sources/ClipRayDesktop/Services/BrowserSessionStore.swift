// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct XBrowserSessionPayload: Decodable, Sendable {
  let cookies: [BrowserSessionCookie]
}

struct BrowserSessionCookie: Codable, Equatable, Sendable {
  let domain: String
  let name: String
  let value: String
  let path: String?
  let secure: Bool?
  let expirationDate: Double?
}

struct TemporaryCookieFile: Sendable {
  let url: URL
  let cleanup: @Sendable () -> Void
}

struct BrowserSessionStatus: Encodable, Sendable {
  let enabled: Bool
  let active: Bool
}

enum BrowserSessionError: Error, Equatable {
  case emptyCookieSet
  case unsupportedDomain
  case invalidCookie
}

final class BrowserSessionStore: @unchecked Sendable {
  static let lifetime: TimeInterval = 30 * 60

  private let lock = NSLock()
  private var cookieJar: String?
  private var expiresAt: Date?

  func replace(with payload: XBrowserSessionPayload, now: Date = .now) throws {
    guard !payload.cookies.isEmpty else { throw BrowserSessionError.emptyCookieSet }
    let rows = try payload.cookies.map(Self.netscapeRow)
    lock.lock()
    cookieJar = "# Netscape HTTP Cookie File\n\(rows.joined(separator: "\n"))\n"
    expiresAt = now.addingTimeInterval(Self.lifetime)
    lock.unlock()
  }

  func makeTemporaryCookieFile(now: Date = .now) throws -> TemporaryCookieFile? {
    lock.lock()
    guard let cookieJar, let expiresAt, expiresAt >= now else {
      self.cookieJar = nil
      self.expiresAt = nil
      lock.unlock()
      return nil
    }
    lock.unlock()

    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("clipray-x-session-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("cookies.txt", isDirectory: false)
    try cookieJar.write(to: url, atomically: true, encoding: .utf8)
    return TemporaryCookieFile(url: url) {
      try? FileManager.default.removeItem(at: directory)
    }
  }

  func clear() {
    lock.lock()
    cookieJar = nil
    expiresAt = nil
    lock.unlock()
  }

  func hasActiveSession(now: Date = .now) -> Bool {
    lock.lock()
    let active = cookieJar != nil && (expiresAt ?? .distantPast) >= now
    if !active {
      cookieJar = nil
      expiresAt = nil
    }
    lock.unlock()
    return active
  }

  private static func netscapeRow(_ cookie: BrowserSessionCookie) throws -> String {
    let domain = cookie.domain.lowercased()
    let normalizedDomain = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
    guard normalizedDomain == "x.com" || normalizedDomain == "twitter.com" else {
      throw BrowserSessionError.unsupportedDomain
    }
    let fields = [
      domain,
      domain.hasPrefix(".") ? "TRUE" : "FALSE",
      cookie.path?.isEmpty == false ? cookie.path! : "/",
      cookie.secure == true ? "TRUE" : "FALSE",
      String(Int(cookie.expirationDate ?? 0)),
      cookie.name,
      cookie.value,
    ]
    guard fields.allSatisfy({ !$0.contains("\t") && !$0.contains("\r") && !$0.contains("\n") }) else {
      throw BrowserSessionError.invalidCookie
    }
    return fields.joined(separator: "\t")
  }
}
