// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ClipRayCore

@Test func siteAuthorizationStatusOmitsSecrets() throws {
  let status = NodeSiteAuthorizationStatus(
    site: .youTube, policy: .nodeBrowser,
    state: .needsBrowserLogin, checkedAt: Date(timeIntervalSince1970: 0)
  )
  let json = try String(decoding: JSONEncoder().encode(status), as: UTF8.self)
  #expect(json.contains("needsBrowserLogin"))
  #expect(!json.localizedCaseInsensitiveContains("cookie"))
  #expect(!json.localizedCaseInsensitiveContains("email"))
}
