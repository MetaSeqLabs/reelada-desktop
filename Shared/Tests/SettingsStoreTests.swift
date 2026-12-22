// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest
@testable import ClipRayCore

final class SettingsStoreTests: XCTestCase {
  func testBrowserSessionSyncToNodeDefaultsToOff() throws {
    let settings = AppSettings()

    XCTAssertFalse(settings.useBrowserSessionsForNode)
  }

  func testNewSettingsPersistSystemAsTheDefaultLanguage() throws {
    let data = try JSONEncoder().encode(AppSettings())
    let values = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

    XCTAssertEqual(values["language"] as? String, "system")
  }

  @MainActor
  func testSelectingChinesePersistsAcrossSettingsStoreInstances() {
    let suiteName = "ClipRayDesktopTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = SettingsStore(defaults: defaults)
    XCTAssertEqual(store.settings.language, .system)

    store.settings.language = .simplifiedChinese

    let reloadedStore = SettingsStore(defaults: defaults)
    XCTAssertEqual(reloadedStore.settings.language, .simplifiedChinese)
  }

  func testLegacyDownloadDirectoryMigratesToSelectableDestination() {
    let legacyDirectory = URL(fileURLWithPath: "/tmp/ClipRay Legacy")
    let settings = AppSettings(downloadDirectory: legacyDirectory)

    XCTAssertEqual(settings.resolvedDestination.directoryURL, legacyDirectory)
    XCTAssertEqual(settings.selectedDestinationID, settings.resolvedDestination.id)
  }

  func testBuiltInDownloadsDestinationCannotBeRemoved() {
    var settings = AppSettings()
    let downloads = settings.destinations.first { $0.isBuiltIn }!

    settings.removeDestination(id: downloads.id)

    XCTAssertTrue(settings.destinations.contains(where: { $0.id == downloads.id }))
  }
}
