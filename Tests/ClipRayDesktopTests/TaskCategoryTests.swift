// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore
import XCTest
@testable import ClipRayDesktop

final class TaskCategoryTests: XCTestCase {
  private let states: [DownloadTaskState] = [
    .inspecting, .ready, .queued, .downloading, .merging, .completed, .failed, .cancelled
  ]

  private var tasks: [DownloadTask] {
    states.map { DownloadTask(sourceURL: URL(string: "https://example.com/video")!, state: $0) }
  }

  func testDownloadingIncludesOnlyTransfersAndMerges() {
    XCTAssertEqual(TaskCategory.downloading.tasks(from: tasks).map(\.state), [.downloading, .merging])
    XCTAssertEqual(TaskCategory.queued.tasks(from: tasks).map(\.state), [.queued])
    XCTAssertEqual(TaskCategory.all.tasks(from: tasks).map(\.state), states)
  }

  func testInspectionAndReadyTasksHaveDedicatedLocalizedFilters() {
    for language in [AppLanguage.english, .simplifiedChinese] {
      let strings = AppStrings(language: language)
      let categories = TaskCategory.allCases
      let inspecting = categories.first { $0.title(using: strings) == strings.inspectingLink }
      let ready = categories.first { $0.title(using: strings) == strings.ready }
      XCTAssertEqual(inspecting?.tasks(from: tasks).map(\.state), [.inspecting])
      XCTAssertEqual(ready?.tasks(from: tasks).map(\.state), [.ready])
    }
  }
}
