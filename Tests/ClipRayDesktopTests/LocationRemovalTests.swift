// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import ClipRayDesktop
import ClipRayCore

final class LocationRemovalTests: XCTestCase {
  func testVisibleNodeSelection() {
    let first = UUID(), second = UUID()
    XCTAssertEqual(TaskListScope.visibleSelection(second, in: [first, second]), second)
    XCTAssertEqual(TaskListScope.visibleSelection(first, in: [second]), second)
    XCTAssertEqual(TaskListScope.visibleSelection(nil, in: [second]), second)
    XCTAssertNil(TaskListScope.visibleSelection(first, in: []))
  }

  @MainActor
  func testRemovingCurrentLocationPersistsAndClearsFilter() throws {
    let name = "LocationRemovalTests.\(UUID())"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = SettingsStore(defaults: defaults)
    let folder = URL(fileURLWithPath: "/tmp/Example", isDirectory: true)
    store.settings.addDestination(directoryURL: folder)
    let id = try XCTUnwrap(store.settings.selectedDestinationID)
    let scope = TaskListScope(category: .all, destinationID: id)
    store.settings.removeDestination(id: id)
    let restored = SettingsStore(defaults: defaults).settings
    XCTAssertTrue(restored.resolvedDestination.isBuiltIn)
    XCTAssertFalse(restored.destinations.contains { $0.directoryURL == folder })
    XCTAssertNil(scope.afterRemovingLocation(id).destinationID)
  }

  func testRemovingDifferentLocationPreservesFilter() {
    let scope = TaskListScope(category: .all, destinationID: UUID())
    XCTAssertEqual(scope.afterRemovingLocation(UUID()), scope)
  }
}
