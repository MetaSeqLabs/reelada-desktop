// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A short-lived, one-time envelope for direct control端 → Node transfer.
/// It is intentionally not Codable through any persistence layer; Codable is
/// used only by the already authenticated peer RPC.
public struct BrowserSessionEnvelope: Codable, Equatable, Sendable {
  public let transferID: UUID
  public let issuedAt: Date
  public let expiresAt: Date
  public let source: String
  public let cookies: [NodeBrowserSessionCookie]

  public init(snapshot: BrowserSessionSnapshot, ttl: TimeInterval, now: Date = .now) throws {
    guard !snapshot.cookies.isEmpty else { throw BrowserSessionProviderError.emptySnapshot }
    guard ttl > 0, ttl <= BrowserSessionBroker.maximumTTL else {
      throw BrowserSessionProviderError.unavailable
    }
    self.transferID = UUID()
    self.issuedAt = now
    self.expiresAt = now.addingTimeInterval(ttl)
    self.source = snapshot.source
    self.cookies = snapshot.cookies
  }

  public var isValid: Bool { expiresAt > .now && expiresAt > issuedAt }

  public func payload() throws -> NodeBrowserSessionPayload {
    try NodeBrowserSessionPayload(cookies: cookies)
  }
}

public actor BrowserSessionBroker {
  public static let maximumTTL: TimeInterval = 24 * 60 * 60

  private var consumedTransferIDs = Set<UUID>()

  public init() {}

  public func authorize(
    provider: any BrowserSessionProviding,
    domains: Set<String>,
    ttl: TimeInterval = 24 * 60 * 60,
    now: Date = .now
  ) async throws -> BrowserSessionEnvelope {
    let snapshot = try await provider.snapshot(domains: domains, now: now)
    let filtered = try snapshot.filtered(to: domains)
    return try BrowserSessionEnvelope(snapshot: filtered, ttl: min(ttl, Self.maximumTTL), now: now)
  }

  /// Returns false for expired or replayed envelopes. The caller is expected
  /// to pass the payload to the receiving store only after this succeeds.
  public func accept(_ envelope: BrowserSessionEnvelope, now: Date = .now) -> Bool {
    guard envelope.expiresAt > now,
          envelope.expiresAt > envelope.issuedAt,
          !consumedTransferIDs.contains(envelope.transferID) else { return false }
    consumedTransferIDs.insert(envelope.transferID)
    return true
  }

  public func clearConsumedTransfers() {
    consumedTransferIDs.removeAll(keepingCapacity: false)
  }
}
