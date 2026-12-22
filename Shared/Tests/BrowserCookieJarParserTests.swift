// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import ClipRayCore

final class BrowserCookieJarParserTests: XCTestCase {
  func testParsesNetscapeCookieJarAndKeepsExpiryAndFlags() throws {
    let data = Data("# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tTRUE\t0\tSID\tvalue\n".utf8)
    let cookies = try BrowserCookieJarParser.parse(data)
    XCTAssertEqual(cookies, [
      NodeBrowserSessionCookie(domain: ".youtube.com", name: "SID", value: "value", path: "/", secure: true, expirationDate: nil)
    ])
  }

  func testSkipsBrowserCookieThatCannotBeSafelyForwardedToNode() throws {
    let data = Data("""
    # Netscape HTTP Cookie File
    .youtube.com\tTRUE\t/\tTRUE\t0\tSID\tvalid-session
    www.youtube.com\tFALSE\t/\tTRUE\t0\tfunnelData\tvalue,with,commas
    \n
    """.utf8)

    let cookies = try BrowserCookieJarParser.parse(data)

    XCTAssertEqual(cookies, [
      NodeBrowserSessionCookie(domain: ".youtube.com", name: "SID", value: "valid-session", path: "/", secure: true, expirationDate: nil)
    ])
  }
}
