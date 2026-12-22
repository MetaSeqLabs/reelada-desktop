// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ClipRayCore

private struct FixtureBrowserProvider: BrowserSessionProviding {
  let snapshotValue: BrowserSessionSnapshot

  func snapshot(domains: Set<String>, now: Date) async throws -> BrowserSessionSnapshot {
    snapshotValue
  }
}

@Test func browserSessionBrokerFiltersDomainsAndCreatesOneTimeEnvelope() async throws {
  let now = Date(timeIntervalSince1970: 1_000)
  let snapshot = try BrowserSessionSnapshot(cookies: [
    NodeBrowserSessionCookie(domain: ".youtube.com", name: "SID", value: "fixture", path: "/", secure: true, expirationDate: 2_000),
    NodeBrowserSessionCookie(domain: ".instagram.com", name: "NOPE", value: "fixture", path: "/", secure: true, expirationDate: 2_000),
  ], source: "fixture", capturedAt: now)
  let broker = BrowserSessionBroker()
  let envelope = try await broker.authorize(
    provider: FixtureBrowserProvider(snapshotValue: snapshot),
    domains: ["youtube.com"],
    ttl: 600,
    now: now
  )

  #expect(envelope.cookies.map(\.domain) == [".youtube.com"])
  #expect(envelope.expiresAt == Date(timeIntervalSince1970: 1_600))
  #expect(await broker.accept(envelope, now: now))
  #expect(!(await broker.accept(envelope, now: now)))
}

@Test func browserSessionBrokerRejectsExpiredEnvelope() async throws {
  let now = Date(timeIntervalSince1970: 1_000)
  let cookie = NodeBrowserSessionCookie(domain: "youtube.com", name: "SID", value: "fixture", path: "/", secure: true, expirationDate: 2_000)
  let snapshot = try BrowserSessionSnapshot(cookies: [cookie], source: "fixture", capturedAt: now)
  let envelope = try BrowserSessionEnvelope(snapshot: snapshot, ttl: 10, now: now)
  let broker = BrowserSessionBroker()

  #expect(!(await broker.accept(envelope, now: Date(timeIntervalSince1970: 1_011))))
}

@Test func browserSessionBrokerCapsLongTTL() async throws {
  let now = Date(timeIntervalSince1970: 1_000)
  let cookie = NodeBrowserSessionCookie(domain: "youtube.com", name: "SID", value: "fixture", path: "/", secure: true, expirationDate: 100_000)
  let snapshot = try BrowserSessionSnapshot(cookies: [cookie], source: "fixture", capturedAt: now)
  let broker = BrowserSessionBroker()
  let envelope = try await broker.authorize(
    provider: FixtureBrowserProvider(snapshotValue: snapshot),
    domains: ["youtube.com"],
    ttl: .infinity,
    now: now
  )

  #expect(envelope.expiresAt == now.addingTimeInterval(BrowserSessionBroker.maximumTTL))
}
