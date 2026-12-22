// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import ClipRayDesktop

final class BrowserSessionStoreTests: XCTestCase {
  func testStoresOnlyXAndTwitterCookiesInAnEphemeralNetscapeJar() throws {
    let store = BrowserSessionStore()
    try store.replace(with: .init(cookies: [
      .init(domain: ".x.com", name: "auth_token", value: "local-only", path: "/", secure: true, expirationDate: 123),
      .init(domain: ".twitter.com", name: "ct0", value: "local-only", path: "/", secure: true, expirationDate: 456),
    ]))

    let file = try XCTUnwrap(store.makeTemporaryCookieFile())
    defer { file.cleanup() }
    let contents = try String(contentsOf: file.url, encoding: .utf8)
    XCTAssertTrue(contents.contains(".x.com\tTRUE\t/\tTRUE\t123\tauth_token\tlocal-only"))
    XCTAssertTrue(contents.contains(".twitter.com\tTRUE\t/\tTRUE\t456\tct0\tlocal-only"))
  }

  func testRejectsCookiesOutsideXAndTwitter() {
    let store = BrowserSessionStore()
    XCTAssertThrowsError(try store.replace(with: .init(cookies: [
      .init(domain: ".example.com", name: "session", value: "no", path: "/", secure: true, expirationDate: nil),
    ])))
  }
}
