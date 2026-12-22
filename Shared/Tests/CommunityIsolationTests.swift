// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import ClipRayCore

final class CommunityIsolationTests: XCTestCase {
  @MainActor
  func testNoSharedProductionStateOrImplicitBrowserAccess() {
    XCTAssertEqual(TaskPersistence.defaultFileURL.deletingLastPathComponent().lastPathComponent, "ReeladaCommunity")
    XCTAssertEqual(SettingsStore.storageKey, "org.reelada.community.settings")
    XCTAssertEqual(AppSettings().browserCookieSource, .none)
    XCTAssertFalse(AppSettings().useBrowserSessionsForNode)
    XCTAssertFalse(AppSettings().useChromeYouTubeSession)
    XCTAssertEqual(ReverseTCPTransport.defaultDirectory.pathComponents.suffix(2), ["ReeladaCommunity", "DirectTCP"])
  }
}
