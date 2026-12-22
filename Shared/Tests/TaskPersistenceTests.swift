// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest
@testable import ClipRayCore

final class TaskPersistenceTests: XCTestCase {
  func testRoundTripsCompletedTask() async throws {
    let fileURL = temporaryFileURL()
    defer { try? FileManager.default.removeItem(at: fileURL) }

    let persistence = TaskPersistence(fileURL: fileURL)
    let task = DownloadTask(
      sourceURL: URL(string: "https://youtu.be/dQw4w9WgXcQ")!,
      state: .completed
    )

    try await persistence.save([task])

    let loadedTasks = try await persistence.load()
    XCTAssertEqual(loadedTasks, [task])
  }

  func testRoundTripsRichTaskMetadata() async throws {
    let fileURL = temporaryFileURL()
    defer { try? FileManager.default.removeItem(at: fileURL) }

    let format = DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4")
    let task = DownloadTask(
      sourceURL: URL(string: "https://youtu.be/metadata")!,
      state: .failed,
      title: "A title",
      thumbnailURL: URL(string: "https://images.example.com/thumbnail.jpg"),
      availableFormats: [format],
      selectedFormatID: format.id,
      targetPath: URL(fileURLWithPath: "/tmp/A title.mp4"),
      failureMessage: "The destination folder is not writable.",
      downloadSpeed: "2.0MiB/s",
      estimatedTimeRemaining: "00:12",
      completedAt: .now
    )

    let persistence = TaskPersistence(fileURL: fileURL)
    try await persistence.save([task])
    let loadedTasks = try await persistence.load()
    XCTAssertEqual(loadedTasks, [task])
  }

  func testLegacyTaskDefaultsToMergedVideoAndOriginalAudio() throws {
    let legacyJSON = """
    {
      "id": "00000000-0000-0000-0000-000000000001",
      "sourceURL": "https://youtu.be/legacy",
      "state": "ready"
    }
    """.data(using: .utf8)!

    let task = try JSONDecoder().decode(DownloadTask.self, from: legacyJSON)

    XCTAssertEqual(task.outputMode, .mergedVideo)
    XCTAssertEqual(task.audioOutputFormat, .original)
  }

  func testLoadReturnsEmptyHistoryWhenNoFileExists() async throws {
    let fileURL = temporaryFileURL()
    defer { try? FileManager.default.removeItem(at: fileURL) }

    let persistence = TaskPersistence(fileURL: fileURL)

    let loadedTasks = try await persistence.load()
    XCTAssertEqual(loadedTasks, [])
  }

  @MainActor
  func testSettingsStoreClampsConcurrentDownloadLimitWhenSaving() throws {
    let temporaryDefaults = try makeTemporaryDefaults()
    defer { temporaryDefaults.defaults.removePersistentDomain(forName: temporaryDefaults.suiteName) }

    let store = SettingsStore(defaults: temporaryDefaults.defaults)
    store.settings.maximumConcurrentDownloads = 99

    XCTAssertEqual(store.settings.maximumConcurrentDownloads, 8)
    let data = try XCTUnwrap(temporaryDefaults.defaults.data(forKey: SettingsStore.storageKey))
    XCTAssertEqual(
      try JSONDecoder().decode(AppSettings.self, from: data).maximumConcurrentDownloads,
      8
    )
  }

  @MainActor
  func testSettingsStoreClampsConcurrentDownloadLimitWhenLoading() throws {
    let temporaryDefaults = try makeTemporaryDefaults()
    defer { temporaryDefaults.defaults.removePersistentDomain(forName: temporaryDefaults.suiteName) }

    let storedSettings = AppSettings(
      downloadDirectory: AppSettings.defaultDownloadDirectory,
      maximumConcurrentDownloads: 0,
      showFloatingBubble: false
    )
    temporaryDefaults.defaults.set(
      try JSONEncoder().encode(storedSettings),
      forKey: SettingsStore.storageKey
    )

    let store = SettingsStore(defaults: temporaryDefaults.defaults)

    XCTAssertEqual(store.settings.maximumConcurrentDownloads, 1)
  }

  private func temporaryFileURL() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("json")
  }

  private func makeTemporaryDefaults() throws -> (suiteName: String, defaults: UserDefaults) {
    let suiteName = "ClipRayDesktopTests.\(UUID().uuidString)"
    return (suiteName, try XCTUnwrap(UserDefaults(suiteName: suiteName)))
  }
}
