// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest
@testable import ClipRayCore

final class DownloadStoreTests: XCTestCase {
  private var persistence: TaskPersistence!
  @MainActor func testAudioNoticeAudioOnly() {
    var task = DownloadTask(sourceURL: URL(string:"https://www.instagram.com/reel/video/")!, state:.ready, outputMode:.audioOnly)
    task.audioNotice = .copyright
    let store = makeStore(downloader: FakeDownloader(inspection: .init(title:"v", formats:[])), maximumConcurrentDownloads:1, tasks:[task])
    store.startDownload(taskID: task.id)
    XCTAssertEqual(store.tasks.first?.state, .ready)
  }

  @MainActor func testAudioNoticeQueuedRetry() {
    var failed = DownloadTask(sourceURL: URL(string: "https://www.instagram.com/reel/video/")!, state: .failed)
    failed.audioNotice = .copyright
    let store = makeStore(downloader: FakeDownloader(), maximumConcurrentDownloads: 1, tasks: [failed])
    store.enqueue(url: URL(string: "https://example.org/occupy-slot")!)
    store.retry(taskID: failed.id)
    let queued = store.tasks.first { $0.id == failed.id }
    XCTAssertEqual(queued?.state, .queued)
    XCTAssertNil(queued?.audioNotice)
  }

  @MainActor func testAudioNoticeRetry() async throws {
    var task = DownloadTask(sourceURL: URL(string: "https://www.instagram.com/reel/video/")!, state: .failed)
    task.audioNotice = .copyright
    let store = makeStore(downloader: FakeDownloader(inspection: .init(title: "video", formats: [])),
                          maximumConcurrentDownloads: 1, tasks: [task])
    store.retry(taskID: task.id)
    await eventually { store.tasks.first?.state == .ready }
    XCTAssertNil(store.tasks.first?.audioNotice)
  }

  override func setUp() {
    super.setUp()
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("ClipRayDesktopTests-\(UUID().uuidString)", isDirectory: true)
      .appendingPathComponent("tasks.json")
    persistence = TaskPersistence(fileURL: fileURL)
  }

  @MainActor
  private func makeStore(
    downloader: any Downloading,
    maximumConcurrentDownloads: Int,
    tasks: [DownloadTask] = []
  ) -> DownloadStore {
    DownloadStore(
      downloader: downloader,
      persistence: persistence,
      settings: AppSettings(maximumConcurrentDownloads: maximumConcurrentDownloads),
      tasks: tasks
    )
  }

  @MainActor
  func testInspectionRetainsMetadataAndWaitsForFormatSelectionBeforeDownload() async throws {
    let format = DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4")
    let thumbnailURL = URL(string: "https://images.example.com/thumbnail.jpg")!
    let fake = FakeDownloader(
      inspection: .init(title: "A useful title", formats: [format], thumbnailURL: thumbnailURL)
    )
    let store = makeStore(downloader: fake, maximumConcurrentDownloads: 1)

    store.enqueue(url: URL(string: "https://youtu.be/metadata")!)
    await eventually { store.tasks.first?.state == .ready }

    let task = try XCTUnwrap(store.tasks.first)
    XCTAssertEqual(task.title, "A useful title")
    XCTAssertEqual(task.availableFormats, [format])
    XCTAssertEqual(task.selectedFormatID, format.id)
    XCTAssertEqual(task.thumbnailURL, thumbnailURL)
    let startedBeforeRequest = await fake.startedTaskIDs
    XCTAssertTrue(startedBeforeRequest.isEmpty)

    store.startDownload(taskID: task.id)
    await eventually { (await fake.startedTaskIDs) == [task.id] }
    let startedAfterRequest = await fake.startedTaskIDs
    XCTAssertEqual(startedAfterRequest, [task.id])
  }

  @MainActor
  func testExplicitEnglishSubtitleBeatsAutomaticDefault() async throws {
    let fake = FakeDownloader(inspection: .init(title: "Video", formats: [], subtitles: [
      .init(id: "automatic:zh-Hans", languageCode: "zh-Hans", label: "中文", isAutomatic: true),
      .init(id: "manual:en", languageCode: "en", label: "English", isAutomatic: false)
    ]))
    let settings = AppSettings()
    let store = DownloadStore(downloader: fake, persistence: persistence, settings: settings)
    for input in ["manual:en", "en", "manual:missing"] {
      let request = try CreateNodeTaskRequest(sourceURL: URL(string: "https://example.com/video")!,
        destinationID: settings.resolvedDestination.id, outputMode: .mergedVideo, selectedFormatID: nil,
        selectedAudioTrackID: nil, selectedSubtitleIDs: [input])
      let id = try XCTUnwrap(store.enqueue(request: request))
      await eventually { store.tasks.first(where: { $0.id == id })?.state == .ready }
      XCTAssertEqual(store.tasks.last?.selectedSubtitleIDs, input == "manual:missing" ? [] : ["manual:en"])
    }
  }

  @MainActor
  func testEnqueuedTaskUsesCurrentDownloadDestination() {
    let destination = DownloadDestination(name: "Media", directoryURL: URL(fileURLWithPath: "/tmp/Media"))
    let settings = AppSettings(destinations: [destination], selectedDestinationID: destination.id)
    let store = DownloadStore(downloader: FakeDownloader(), persistence: persistence, settings: settings)

    store.enqueue(url: URL(string: "https://youtu.be/destination")!)

    XCTAssertEqual(store.tasks.first?.destinationURL, destination.directoryURL)
  }

  @MainActor
  func testReadyTaskCanChangeOutputModeAndAudioFormat() {
    let task = DownloadTask(sourceURL: URL(string: "https://youtu.be/output-mode")!, state: .ready)
    let store = makeStore(downloader: FakeDownloader(), maximumConcurrentDownloads: 1, tasks: [task])

    store.selectOutputMode(taskID: task.id, mode: .audioOnly)
    store.selectAudioOutputFormat(taskID: task.id, format: .mp3)

    XCTAssertEqual(store.tasks[0].outputMode, .audioOnly)
    XCTAssertEqual(store.tasks[0].audioOutputFormat, .mp3)
  }

  func testDestinationHistoryFilterIncludesOnlyTasksStoredInSelectedDirectory() {
    let movies = DownloadDestination(name: "Movies", directoryURL: URL(fileURLWithPath: "/tmp/Movies"))
    let clips = DownloadDestination(name: "Clips", directoryURL: URL(fileURLWithPath: "/tmp/Clips"))
    let tasks = [
      DownloadTask(sourceURL: URL(string: "https://example.com/movies")!, state: .completed, destinationURL: movies.directoryURL),
      DownloadTask(sourceURL: URL(string: "https://example.com/clips")!, state: .completed, destinationURL: clips.directoryURL)
    ]

    let filtered = tasks.filter { $0.destinationURL == movies.directoryURL }

    XCTAssertEqual(filtered.map(\.sourceURL), [URL(string: "https://example.com/movies")!])
  }

  @MainActor
  func testReadyTaskDestinationOverrideDoesNotChangeNewTaskDestination() {
    let first = DownloadDestination(name: "First", directoryURL: URL(fileURLWithPath: "/tmp/First"))
    let second = DownloadDestination(name: "Second", directoryURL: URL(fileURLWithPath: "/tmp/Second"))
    let settings = AppSettings(destinations: [first, second], selectedDestinationID: first.id)
    let readyTask = DownloadTask(sourceURL: URL(string: "https://youtu.be/first")!, state: .ready, destinationURL: first.directoryURL)
    let store = DownloadStore(downloader: FakeDownloader(), persistence: persistence, settings: settings, tasks: [readyTask])

    store.selectDestination(taskID: readyTask.id, destinationID: second.id)
    store.enqueue(url: URL(string: "https://youtu.be/second")!)

    XCTAssertEqual(store.tasks.first?.destinationURL, second.directoryURL)
    XCTAssertEqual(store.tasks.last?.destinationURL, first.directoryURL)
  }

  @MainActor
  func testDownloadUsesTaskSpecificDestination() async throws {
    let destination = DownloadDestination(name: "Exports", directoryURL: URL(fileURLWithPath: "/tmp/Exports"))
    let fake = FakeDownloader()
    let readyTask = DownloadTask(sourceURL: URL(string: "https://youtu.be/export")!, state: .ready, destinationURL: destination.directoryURL)
    let store = DownloadStore(
      downloader: fake,
      persistence: persistence,
      settings: AppSettings(destinations: [destination], selectedDestinationID: destination.id),
      tasks: [readyTask]
    )

    store.startDownload(taskID: readyTask.id)
    await eventually { !(await fake.startedDirectories).isEmpty }

    let directories = await fake.startedDirectoriesSnapshot()
    XCTAssertEqual(directories, [destination.directoryURL])
  }

  @MainActor
  func testFailureRetainsActionableMessage() async throws {
    let fake = FakeDownloader(error: DownloaderError.processFailed(status: 2, detail: nil))
    let store = makeStore(downloader: fake, maximumConcurrentDownloads: 1)

    store.enqueue(url: URL(string: "https://youtu.be/failure")!)
    await eventually { store.tasks.first?.state == .ready }
    let taskID = try XCTUnwrap(store.tasks.first?.id)
    store.startDownload(taskID: taskID)
    await eventually { store.tasks.first?.state == .failed }

    XCTAssertEqual(store.tasks.first?.failureMessage, "yt-dlp exited with status 2.")
  }

  @MainActor
  func testStartingReadyTaskTwiceCreatesOnlyOneWorker() async throws {
    let fake = FakeDownloader()
    let store = makeStore(downloader: fake, maximumConcurrentDownloads: 1)
    store.enqueue(url: URL(string: "https://youtu.be/deduplicate")!)
    await eventually { store.tasks.first?.state == .ready }
    let taskID = try XCTUnwrap(store.tasks.first?.id)

    store.startDownload(taskID: taskID)
    store.startDownload(taskID: taskID)
    await eventually { (await fake.startedTaskIDs).count == 1 }

    let startedTaskIDs = await fake.startedTaskIDs
    XCTAssertEqual(startedTaskIDs, [taskID])
    XCTAssertEqual(store.tasks.first?.state, .downloading)
  }

  @MainActor
  func testProgressDoesNotResetBeforeMerge() async throws {
    let fake = FakeDownloader(progressUpdates: [
      .init(fraction: 0.99),
      .init(fraction: 0.001, speed: "sample", isLocalTransferMeasurement: true)
    ])
    let store = makeStore(downloader: fake, maximumConcurrentDownloads: 1)
    store.enqueue(url: URL(string: "https://youtu.be/merge-test")!)
    await eventually { store.tasks.first?.state == .ready }
    let id = try XCTUnwrap(store.tasks.first?.id)
    store.startDownload(taskID: id)
    await eventually { store.tasks.first?.downloadSpeed == "sample" }
    XCTAssertEqual(store.progressByTaskID[id], 0.99)
  }

  @MainActor
  func testLocalTransferSpeedDoesNotGetOverwrittenByToolProgress() async throws {
    let fake = FakeDownloader(progressUpdates: [
      .init(speed: "12.0 MB/s"),
      .init(speed: "10.1 MB/s", isLocalTransferMeasurement: true),
      .init(speed: "12.4 MB/s")
    ])
    let store = makeStore(downloader: fake, maximumConcurrentDownloads: 1)
    store.enqueue(url: URL(string: "https://youtu.be/local-speed")!)
    await eventually { store.tasks.first?.state == .ready }
    let taskID = try XCTUnwrap(store.tasks.first?.id)

    store.startDownload(taskID: taskID)
    await eventually { store.tasks.first?.downloadSpeed == "10.1 MB/s" }

    XCTAssertEqual(store.tasks.first?.downloadSpeed, "10.1 MB/s")
  }

  @MainActor
  func testFailedCategoryContainsOnlyFailedTasks() {
    let store = makeStore(downloader: FakeDownloader(), maximumConcurrentDownloads: 1, tasks: [
      DownloadTask(sourceURL: URL(string: "https://youtu.be/failed")!, state: .failed),
      DownloadTask(sourceURL: URL(string: "https://youtu.be/completed")!, state: .completed)
    ])

    XCTAssertEqual(store.tasks(in: .failed).count, 1)
  }

  @MainActor
  func testDeletingFailedTaskRemovesItFromHistoryAndPersistence() async throws {
    let failed = DownloadTask(sourceURL: URL(string: "https://youtu.be/failed")!, state: .failed)
    let completed = DownloadTask(sourceURL: URL(string: "https://youtu.be/completed")!, state: .completed)
    let store = makeStore(
      downloader: FakeDownloader(),
      maximumConcurrentDownloads: 1,
      tasks: [failed, completed]
    )

    store.deleteRecord(taskID: failed.id)

    XCTAssertEqual(store.tasks.map(\.id), [completed.id])
    await eventually {
      let persistedTasks = try? await self.persistence.load()
      return persistedTasks?.map(\.id) == [completed.id]
    }
  }

  @MainActor
  func testDeletingTerminalTasksLeavesNonTerminalTaskInHistory() {
    let completed = DownloadTask(sourceURL: URL(string: "https://youtu.be/completed")!, state: .completed)
    let failed = DownloadTask(sourceURL: URL(string: "https://youtu.be/failed")!, state: .failed)
    let cancelled = DownloadTask(sourceURL: URL(string: "https://youtu.be/cancelled")!, state: .cancelled)
    let queued = DownloadTask(sourceURL: URL(string: "https://youtu.be/queued")!, state: .queued)
    let store = makeStore(
      downloader: FakeDownloader(),
      maximumConcurrentDownloads: 1,
      tasks: [completed, failed, cancelled, queued]
    )

    store.deleteRecord(taskID: completed.id)
    store.deleteRecord(taskID: failed.id)
    store.deleteRecord(taskID: cancelled.id)

    XCTAssertEqual(store.tasks.map(\.id), [queued.id])
  }

  @MainActor
  func testDeletingQueuedTaskLeavesHistoryUnchanged() {
    let queued = DownloadTask(sourceURL: URL(string: "https://youtu.be/queued")!, state: .queued)
    let store = makeStore(
      downloader: FakeDownloader(),
      maximumConcurrentDownloads: 1,
      tasks: [queued]
    )

    store.deleteRecord(taskID: queued.id)

    XCTAssertEqual(store.tasks.map(\.id), [queued.id])
  }

  @MainActor
  func testStartsNoMoreThanConfiguredTasks() async throws {
    let fake = FakeDownloader()
    let store = makeStore(downloader: fake, maximumConcurrentDownloads: 2)

    store.enqueue(url: URL(string: "https://youtu.be/a")!)
    store.enqueue(url: URL(string: "https://youtu.be/b")!)
    store.enqueue(url: URL(string: "https://youtu.be/c")!)
    await eventually { store.tasks.filter { $0.state == .ready }.count == 3 }
    for task in store.tasks { store.startDownload(taskID: task.id) }
    await eventually { (await fake.startedTaskIDs).count == 2 }

    let startedTaskIDs = await fake.startedTaskIDs
    XCTAssertEqual(startedTaskIDs.count, 2)
    XCTAssertEqual(store.tasks.filter { $0.state == .downloading }.count, 2)
    XCTAssertEqual(store.tasks.filter { $0.state == .queued }.count, 1)
  }

  @MainActor func testQueueRestartsInClickOrderWithoutStartingUnrequestedTasks() async throws {
    let rows = (0..<4).map { DownloadTask(sourceURL: URL(string: "https://example.org/\($0)")!, state: .ready) }
    let first = makeStore(downloader: FakeDownloader(), maximumConcurrentDownloads: 1, tasks: rows)
    for i in [0, 2, 1, 2] { first.startDownload(taskID: rows[i].id) }
    XCTAssertEqual(first.tasks.map(\.state), [.downloading, .queued, .queued, .ready])
    await eventually { (try? await self.persistence.load().filter { $0.state == .queued }.count) == 2 }
    let frozen = try await persistence.load()
    let fake = FakeDownloader()
    let recovered = makeStore(downloader: fake, maximumConcurrentDownloads: 1)
    XCTAssertEqual(frozen.map(\.state), [.downloading, .queued, .queued, .ready])
    await recovered.loadPersistedTasks()
    for i in [0, 2, 1] {
      await eventually { await fake.startedTaskIDs.last == rows[i].id }
      let last = await fake.startedTaskIDs.last
      XCTAssertEqual(last, rows[i].id)
      await recovered.cancel(taskID: rows[i].id)
    }
    XCTAssertEqual(recovered.tasks.last?.state, .ready)
    await first.cancel(taskID: rows[2].id)
    await first.cancel(taskID: rows[1].id)
    await first.cancel(taskID: rows[0].id)
  }

  @MainActor func testQueueCancellationIsDurableBeforeReturning() async throws {
    let rows = ["one", "two"].map { DownloadTask(sourceURL: URL(string: "https://example.org/\($0)")!, state: .ready) }
    let store = makeStore(downloader: FakeDownloader(), maximumConcurrentDownloads: 1, tasks: rows)
    for row in rows { store.startDownload(taskID: row.id) }
    await eventually { (try? await self.persistence.load().last?.state) == .queued }
    await store.cancel(taskID: rows[1].id)
    let saved = try await persistence.load()
    XCTAssertEqual(saved.last?.state, .cancelled)
    await store.cancel(taskID: rows[0].id)
  }

  @MainActor func testCancelledQueueEntryDoesNotRestartAndIncreasingLimitDrainsQueue() async throws {
    let rows = (0..<3).map { DownloadTask(sourceURL: URL(string: "https://example.org/\($0)")!, state: .ready) }
    let fake = FakeDownloader()
    let store = makeStore(downloader: fake, maximumConcurrentDownloads: 1, tasks: rows)
    for row in rows { store.startDownload(taskID: row.id) }
    await store.cancel(taskID: rows[1].id)
    store.update(settings: AppSettings(maximumConcurrentDownloads: 2))
    await eventually { await fake.startedTaskIDs.count == 2 }
    XCTAssertEqual(store.tasks.map(\.state), [.downloading, .cancelled, .downloading])
    await eventually { (try? await self.persistence.load().map(\.state)) == [.downloading, .cancelled, .downloading] }
    let disk = try await persistence.load()
    XCTAssertEqual(disk.map(\.state), [.downloading, .cancelled, .downloading])
    await store.cancel(taskID: rows[0].id)
    await store.cancel(taskID: rows[2].id)
  }

  @MainActor func testRestoreMergingPreservesSettingsAndInspectionDoesNotAutoDownload() async throws {
    let media = DownloadTask(sourceURL: URL(string: "https://example.org/merge")!, state: .merging,
      availableFormats: [.init(id: "137", label: "1080p", fileExtension: "mp4")], selectedFormatID: "137")
    let link = DownloadTask(sourceURL: URL(string: "https://example.org/link")!, state: .inspecting)
    try await persistence.save([link, media])
    let fake = FakeDownloader()
    let store = makeStore(downloader: fake, maximumConcurrentDownloads: 2)
    await store.loadPersistedTasks()
    await eventually { store.tasks.first?.state == .ready }
    XCTAssertEqual(store.tasks.map(\.state), [.ready, .downloading])
    XCTAssertEqual(store.tasks.last?.selectedFormatID, "137")
    await store.cancel(taskID: media.id)
  }

  @MainActor
  func testCancelKeepsTargetWhenEarlierHistoryIsRemoved() async {
    let url = URL(string: "https://example.org/media")!
    let prior = DownloadTask(sourceURL: url, state: .completed)
    let target = DownloadTask(sourceURL: url, state: .ready)
    let next = DownloadTask(sourceURL: url, state: .completed)
    let fake = FakeDownloader()
    let store = makeStore(downloader: fake, maximumConcurrentDownloads: 1, tasks: [prior, target, next])
    await fake.setCancellationHook { [weak store] in
      store?.deleteRecord(taskID: prior.id)
    }
    store.startDownload(taskID: target.id)
    await eventually { await fake.startedTaskIDs.contains(target.id) }
    await store.cancel(taskID: target.id)
    XCTAssertEqual(store.tasks.map(\.id), [target.id, next.id])
    XCTAssertEqual(store.tasks.first { $0.id == target.id }?.state, .cancelled)
    XCTAssertEqual(store.tasks.last?.state, .completed)
  }

  @MainActor
  func testCancellingActiveTaskStartsNextQueuedTask() async throws {
    let fake = FakeDownloader()
    let store = makeStore(downloader: fake, maximumConcurrentDownloads: 1)

    store.enqueue(url: URL(string: "https://youtu.be/a")!)
    store.enqueue(url: URL(string: "https://youtu.be/b")!)
    await eventually { store.tasks.filter { $0.state == .ready }.count == 2 }
    for task in store.tasks { store.startDownload(taskID: task.id) }
    await eventually { (await fake.startedTaskIDs).count == 1 }

    let activeTaskIDs = await fake.startedTaskIDs
    let firstTaskID = try XCTUnwrap(activeTaskIDs.first)
    await store.cancel(taskID: firstTaskID)
    await eventually { (await fake.startedTaskIDs).count == 2 }

    let startedTaskIDs = await fake.startedTaskIDs
    XCTAssertEqual(startedTaskIDs.count, 2)
    XCTAssertEqual(store.tasks.first?.state, .cancelled)
    XCTAssertEqual(store.tasks.last?.state, .downloading)
  }

  @MainActor
  func testDownloadWithoutOutputPathFailsWithActionableMessage() async throws {
    let fake = FakeDownloader(completedResult: .init(outputURL: nil))
    let store = makeStore(downloader: fake, maximumConcurrentDownloads: 1)

    store.enqueue(url: URL(string: "https://youtu.be/no-output")!)
    await eventually { store.tasks.first?.state == .ready }
    let taskID = try XCTUnwrap(store.tasks.first?.id)
    store.startDownload(taskID: taskID)
    await eventually { store.tasks.first?.state == .failed }

    XCTAssertEqual(
      store.tasks.first?.failureMessage,
      "Download finished without an output file. Check yt-dlp output and try again."
    )
    XCTAssertNil(store.tasks.first?.targetPath)
  }

}

private actor FakeDownloader: Downloading {
  private let inspection: DownloadInspection
  private let error: Error?
  private let completedResult: DownloadResult?
  private let progressUpdates: [DownloadProgress]
  private(set) var startedTaskIDs: [UUID] = []
  private(set) var startedDirectories: [URL] = []
  private var completions: [UUID: CheckedContinuation<Void, Never>] = [:]

  init(
    inspection: DownloadInspection = .init(title: "Test video", formats: []),
    error: Error? = nil,
    completedResult: DownloadResult? = nil,
    progressUpdates: [DownloadProgress] = []
  ) {
    self.inspection = inspection
    self.error = error
    self.completedResult = completedResult
    self.progressUpdates = progressUpdates
  }

  func inspect(task: DownloadTask) async throws -> DownloadInspection {
    inspection
  }

  func start(
    task: DownloadTask,
    format: DownloadFormat,
    directory: URL,
    progress: @escaping @Sendable (DownloadProgress) async -> Void,
    didStart: @escaping @Sendable () async -> Void,
    didMerge: @escaping @Sendable () async -> Void
  ) async throws -> DownloadResult {
    await didStart()
    startedTaskIDs.append(task.id)
    startedDirectories.append(directory)
    for update in progressUpdates {
      await progress(update)
    }
    if let error { throw error }
    if let completedResult { return completedResult }
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        completions[task.id] = continuation
      }
    } onCancel: {
      Task { await self.finish(taskID: task.id) }
    }
    try Task.checkCancellation()
    return .init(outputURL: directory.appendingPathComponent("test.mp4"))
  }

  func cancel(taskID: UUID) async {
    await cancellationHook?()
    finish(taskID: taskID)
  }

  private var cancellationHook: (@MainActor @Sendable () -> Void)?
  func setCancellationHook(_ hook: @escaping @MainActor @Sendable () -> Void) {
    cancellationHook = hook
  }

  func startedDirectoriesSnapshot() -> [URL] {
    startedDirectories
  }

  private func finish(taskID: UUID) {
    completions.removeValue(forKey: taskID)?.resume()
  }
}

@MainActor
private func eventually(
  timeout: Duration = .seconds(1),
  condition: @escaping @MainActor () async -> Bool
) async {
  let clock = ContinuousClock()
  let deadline = clock.now + timeout
  while !(await condition()) && clock.now < deadline {
    try? await Task.sleep(for: .milliseconds(10))
  }
}
