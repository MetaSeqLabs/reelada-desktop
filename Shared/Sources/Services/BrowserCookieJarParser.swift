// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Parses the short-lived Netscape jar produced by yt-dlp's browser bridge.
/// Cookies that cannot pass the Node payload's strict transport validation are
/// ignored here at the browser boundary, rather than rejecting an otherwise
/// valid authorized session.
public enum BrowserCookieJarParser {
  public static func parse(_ data: Data) throws -> [NodeBrowserSessionCookie] {
    let text = String(decoding: data, as: UTF8.self)
    return text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).compactMap { raw in
      let line = String(raw)
      guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
      let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard fields.count == 7,
            let secure = Bool(fields[3].lowercased() == "true" ? "true" : "false"),
            let expiry = Double(fields[4]), expiry >= 0 else { return nil }
      let cookie = NodeBrowserSessionCookie(
        domain: fields[0], name: fields[5], value: fields[6], path: fields[2],
        secure: secure, expirationDate: expiry == 0 ? nil : expiry
      )
      guard (try? NodeBrowserSessionPayload(cookies: [cookie])) != nil else { return nil }
      return cookie
    }
  }
}
