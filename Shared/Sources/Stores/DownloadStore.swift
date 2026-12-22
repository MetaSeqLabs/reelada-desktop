// SPDX-License-Identifier: Apache-2.0
import AppKit
import Combine
import Foundation

@MainActor
public final class DownloadStore: ObservableObject {
  private static let fallbackFormat = DownloadFormat(
    id: "bestvideo[ext=mp4]",
    label: "Best available MP4",
    fileExtension: "mp4"
  )

  private let downloader: any Downloading
  private let persistence: TaskPersistence
  public var prepareWebsite: ((URL) async throws -> Void)?
  public typealias WebsiteResult = @MainActor (Error?) -> Void
  public var websiteResultHandler: ((URL) -> WebsiteResult)?
  private var settings: AppSettings
  private var maximumConcurrentDownloads: Int
  private var activeTaskIDs: Set<UUID> = []
  private var didLoadTasks = false
  private var scheduling = false
  private var locallyMeasuredTaskIDs: Set<UUID> = []
  private var workers: [UUID: Task<Void, Never>] = [:]
  private var persistenceWorker: Task<Void, Never>?
  @Published public private(set) var persistenceError: Error?
  private var destinationValidator: @MainActor @Sendable (URL) -> Bool = { _ in true }

  @Published public private(set) var tasks: [DownloadTask]
  @Published public private(set) var progressByTaskID: [UUID: Double] = [:]
  @Published public private(set) var transferredBytesByTaskID: [UUID: Int64] = [:]

  public init(
    downloader: any Downloading = DownloaderService(),
    persistence: TaskPersistence = TaskPersistence(),
    settings: AppSettings = AppSettings(),
    tasks: [DownloadTask] = []
  ) {
    self.downloader = downloader
    self.persistence = persistence
    let clampedSettings = settings.clamped()
    self.settings = clampedSettings
    maximumConcurrentDownloads = clampedSettings.maximumConcurrentDownloads
    self.tasks = tasks
  }

  convenience init(
    downloader: any Downloading,
    maximumConcurrentDownloads: Int
  ) {
    self.init(
      downloader: downloader,
      settings: AppSettings(maximumConcurrentDownloads: maximumConcurrentDownloads)
    )
  }

  public func loadPersistedTasks() async {
    guard !didLoadTasks else { return }
    didLoadTasks = true
    guard let persistedTasks = try? await persistence.load() else {
      didLoadTasks = false
      return
    }
    tasks = persistedTasks.map { task in
      var task = task
      if task.destinationURL == nil {
        task.destinationURL = settings.resolvedDestination.directoryURL
      }
      switch task.state {
      case .inspecting, .downloading, .merging:
        // Legacy snapshots had no explicit order. Only active transfers imply consent.
        task.downloadOrder = task.state == .inspecting ? nil : (task.downloadOrder ?? 0)
        task.state = .queued
        task.downloadSpeed = nil
        task.estimatedTimeRemaining = nil
      case .queued, .ready, .completed, .failed, .cancelled:
        break
      }
      return task
    }
    persist()
    scheduleWork()
  }

  @discardableResult
  public func enqueue(url: URL) -> UUID {
    enqueue(DownloadTask(sourceURL: url, destinationURL: settings.resolvedDestination.directoryURL))
  }

  /// Atomically creates a task with the LAN client's requested configuration
  /// before inspection begins. Later inspection retains only options that the
  /// source actually supports.
  @discardableResult
  public func enqueue(request: CreateNodeTaskRequest) -> UUID? {
    guard let destination = settings.destinations.first(where: { $0.id == request.destinationID }) else {
      return nil
    }
    return enqueue(DownloadTask(
      sourceURL: request.sourceURL,
      selectedFormatID: request.selectedFormatID,
      selectedAudioTrackID: request.selectedAudioTrackID,
      selectedSubtitleIDs: request.selectedSubtitleIDs,
      subtitleOutput: request.subtitleOutput,
      outputMode: request.outputMode,
      audioOutputFormat: request.audioOutputFormat,
      destinationURL: destination.directoryURL
    ))
  }

  @discardableResult
  private func enqueue(_ task: DownloadTask) -> UUID {
    tasks.append(task)
    persist()
    scheduleWork()
    return task.id
  }

  public func tasks(in state: DownloadTaskState) -> [DownloadTask] {
    tasks.filter { $0.state == state }
  }

  public func selectFormat(taskID: UUID, formatID: String) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }),
          tasks[index].state == .ready,
          tasks[index].availableFormats.contains(where: { $0.id == formatID }) else { return }
    tasks[index].selectedFormatID = formatID
    persist()
  }

  public func selectDestination(taskID: UUID, destinationID: UUID) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }),
          tasks[index].state == .ready,
          let destination = settings.destinations.first(where: { $0.id == destinationID }) else { return }
    tasks[index].destinationURL = destination.directoryURL
    persist()
  }

  public func updateDestinations(_ destinations: [DownloadDestination], selectedDestinationID: UUID?) {
    settings.destinations = destinations
    settings.selectedDestinationID = selectedDestinationID
    settings.downloadDirectory = settings.resolvedDestination.directoryURL
  }

  public func setDestinationValidator(
    _ validator: @escaping @MainActor @Sendable (URL) -> Bool
  ) {
    destinationValidator = validator
  }

  public func selectAudioTrack(taskID: UUID, audioTrackID: String) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }),
          tasks[index].state == .ready,
          tasks[index].availableAudioTracks.contains(where: { $0.id == audioTrackID }) else { return }
    tasks[index].selectedAudioTrackID = audioTrackID
    persist()
  }

  public func selectOutputMode(taskID: UUID, mode: DownloadOutputMode) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }), tasks[index].state == .ready else { return }
    tasks[index].outputMode = mode
    persist()
  }

  public func selectAudioOutputFormat(taskID: UUID, format: AudioOutputFormat) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }), tasks[index].state == .ready else { return }
    tasks[index].audioOutputFormat = format
    persist()
  }

  public func toggleSubtitle(taskID: UUID, subtitleID: String) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }),
          tasks[index].state == .ready,
          tasks[index].availableSubtitles.contains(where: { $0.id == subtitleID }) else { return }
    if let selectedIndex = tasks[index].selectedSubtitleIDs.firstIndex(of: subtitleID) {
      tasks[index].selectedSubtitleIDs.remove(at: selectedIndex)
    } else {
      tasks[index].selectedSubtitleIDs.append(subtitleID)
    }
    tasks[index].selectedSubtitleID = tasks[index].selectedSubtitleIDs.first
    persist()
  }

  public func clearSubtitles(taskID: UUID) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }),
          tasks[index].state == .ready else { return }
    tasks[index].selectedSubtitleIDs = []
    tasks[index].selectedSubtitleID = nil
    persist()
  }

  public func selectSubtitleOutput(taskID: UUID, output: SubtitleOutput) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }),
          tasks[index].state == .ready,
          !tasks[index].selectedSubtitleIDs.isEmpty else { return }
    tasks[index].subtitleOutput = output
    persist()
  }

  public func startDownload(taskID: UUID) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }), tasks[index].canStartMedia else { return }
    tasks[index].downloadOrder = (tasks.compactMap(\.downloadOrder).max() ?? 0) + 1
    updateState(.queued, taskID: taskID)
    scheduleWork()
  }

  private func startReservedDownload(_ task: DownloadTask) {
    let directory = task.destinationURL ?? settings.resolvedDestination.directoryURL
    guard destinationValidator(directory) else {
      fail(taskID: task.id, error: DownloadStoreError.destinationUnavailable)
      return
    }
    guard activeTaskIDs.insert(task.id).inserted else { return }
    // Reserve the slot and leave the ready state synchronously, before the
    // asynchronous worker can be scheduled by a second button click.
    updateState(.downloading, taskID: task.id)
    startDownload(task)
  }

  public func retry(taskID: UUID) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
    guard tasks[index].state == .failed || tasks[index].state == .cancelled else { return }

    tasks[index].state = .queued
    tasks[index].downloadOrder = nil
    tasks[index].audioNotice = nil
    tasks[index].failureMessage = nil
    tasks[index].downloadSpeed = nil
    tasks[index].estimatedTimeRemaining = nil
    tasks[index].completedAt = nil
    persist()
    scheduleWork()
  }

  public func deleteRecord(taskID: UUID) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }),
          tasks[index].state.isTerminal else { return }

    tasks.remove(at: index)
    progressByTaskID[taskID] = nil
    transferredBytesByTaskID[taskID] = nil
    locallyMeasuredTaskIDs.remove(taskID)
    persist()
  }

  public func update(settings: AppSettings) {
    let settings = settings.clamped()
    self.settings = settings
    maximumConcurrentDownloads = settings.maximumConcurrentDownloads
    scheduleWork()
  }

  public func cancel(taskID: UUID) async {
    guard let task = tasks.first(where: { $0.id == taskID }), !task.state.isTerminal else { return }
    guard let worker = workers[taskID] else {
      finish(taskID: taskID, state: .cancelled)
      await flushPersistence()
      return
    }
    worker.cancel()
    await downloader.cancel(taskID: taskID)
    await worker.value

    // History can move or disappear while suspended. Never finish a new retry
    // with the same UUID, or use an index captured before either await.
    if workers[taskID] == worker { finish(taskID: taskID, state: .cancelled) }
    await flushPersistence()
  }

  private func scheduleWork() {
    // A revoked destination can fail synchronously and re-enter finish().
    guard !scheduling else { return }
    scheduling = true
    defer { scheduling = false }
    while activeTaskIDs.count < maximumConcurrentDownloads {
      let queue = tasks.lazy.filter { $0.state == .queued }
      guard let next = queue.min(by: { ($0.downloadOrder ?? Int.max) < ($1.downloadOrder ?? Int.max) }) else { break }
      if next.downloadOrder != nil {
        startReservedDownload(next)
      } else {
        startInspection(next)
      }
    }
  }

  private func startInspection(_ task: DownloadTask) {
    activeTaskIDs.insert(task.id)
    if let index = tasks.firstIndex(where: { $0.id == task.id }) { tasks[index].audioNotice = nil }
    updateState(.inspecting, taskID: task.id)

    workers[task.id] = Task { [weak self, downloader] in
      var report: WebsiteResult?
      do {
        try await self?.prepareWebsite?(task.sourceURL)
        try Task.checkCancellation()
        report = self?.websiteResultHandler?(task.sourceURL)
        let inspection = try await downloader.inspect(task: task)
        try Task.checkCancellation()
        report?(nil)
        self?.completeInspection(taskID: task.id, inspection: inspection)
      } catch is CancellationError {
        self?.finish(taskID: task.id, state: .cancelled)
      } catch {
        report?(error)
        self?.fail(taskID: task.id, error: error)
      }
    }
  }

  private func completeInspection(taskID: UUID, inspection: DownloadInspection) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }), tasks[index].state == .inspecting else {
      return
    }
    let formats = inspection.formats.isEmpty ? [Self.fallbackFormat] : inspection.formats
    tasks[index].audioNotice = inspection.audioNotice
    tasks[index].title = inspection.title
    tasks[index].thumbnailURL = inspection.thumbnailURL
    tasks[index].availableFormats = formats
    if !formats.contains(where: { $0.id == tasks[index].selectedFormatID }) {
      tasks[index].selectedFormatID = formats.first?.id
    }
    tasks[index].availableAudioTracks = inspection.audioTracks
    if !inspection.audioTracks.contains(where: { $0.id == tasks[index].selectedAudioTrackID }) {
      tasks[index].selectedAudioTrackID = inspection.audioTracks.first?.id
    }
    tasks[index].availableSubtitles = inspection.subtitles
    let requested = tasks[index].selectedSubtitleIDs
    var seen = Set<String>()
    tasks[index].selectedSubtitleIDs = requested.compactMap { raw in
      let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      let matches = inspection.subtitles.filter { $0.languageCode.caseInsensitiveCompare(key) == .orderedSame }
      guard let subtitle = inspection.subtitles.first(where: { $0.id == key })
        ?? matches.first(where: { !$0.isAutomatic }) ?? matches.first,
        seen.insert(subtitle.id).inserted else { return nil }
      return subtitle.id
    }
    // An unavailable explicit choice must not silently select a different language.
    if requested.isEmpty, let preferredSubtitleID = preferredSubtitleID(from: inspection.subtitles) {
      tasks[index].selectedSubtitleIDs = [preferredSubtitleID]
    }
    tasks[index].selectedSubtitleID = tasks[index].selectedSubtitleIDs.first
    activeTaskIDs.remove(taskID)
    workers[taskID] = nil
    updateState(.ready, taskID: taskID)
    scheduleWork()
  }

  private func preferredSubtitleID(from subtitles: [DownloadSubtitle]) -> String? {
    let manual = subtitles.filter { !$0.isAutomatic }
    let preferredCodes = ["zh-Hans", "zh-CN", "zh", "en"]
    for code in preferredCodes {
      if let subtitle = manual.first(where: { $0.languageCode == code }) ?? subtitles.first(where: { $0.languageCode == code }) {
        return subtitle.id
      }
    }
    return manual.first?.id ?? subtitles.first?.id
  }

  private func startDownload(_ task: DownloadTask) {
    guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
    let format = tasks[index].selectedFormat ?? Self.fallbackFormat
    let directory = tasks[index].destinationURL ?? settings.resolvedDestination.directoryURL
    tasks[index].destinationURL = directory
    let task = tasks[index]
    workers[task.id] = Task { [weak self, downloader, directory] in
      var report: WebsiteResult?
      do {
        guard self?.destinationValidator(directory) == true else {
          throw DownloadStoreError.destinationUnavailable
        }
        try await self?.prepareWebsite?(task.sourceURL)
        try Task.checkCancellation()
        report = self?.websiteResultHandler?(task.sourceURL)
        let result = try await downloader.start(
          task: task,
          format: format,
          directory: directory,
          progress: { [weak self] update in
            await self?.updateProgress(update, taskID: task.id)
          },
          didStart: { [weak self] in
            await self?.updateState(.downloading, taskID: task.id)
          },
          didMerge: { [weak self] in
            await self?.updateState(.merging, taskID: task.id)
          }
        )
        report?(nil)
        self?.completeDownload(taskID: task.id, result: result)
      } catch is CancellationError {
        self?.finish(taskID: task.id, state: .cancelled)
      } catch {
        report?(error)
        self?.fail(taskID: task.id, error: error)
      }
    }
  }

  private func completeDownload(taskID: UUID, result: DownloadResult) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
    guard let outputURL = result.outputURL else {
      fail(taskID: taskID, error: DownloadStoreError.missingOutputPath)
      return
    }
    tasks[index].targetPath = outputURL
    tasks[index].completedAt = .now
    tasks[index].failureMessage = nil
    finish(taskID: taskID, state: .completed)
  }

  private func fail(taskID: UUID, error: Error) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
    tasks[index].failureMessage = actionableMessage(for: error)
    finish(taskID: taskID, state: .failed)
  }

  private func actionableMessage(for error: Error) -> String {
    if let localized = error as? LocalizedError, let message = localized.errorDescription {
      return message
    }
    return error.localizedDescription
  }

  private func updateState(_ state: DownloadTaskState, taskID: UUID) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }) else { return }
    guard !tasks[index].state.isTerminal else { return }
    tasks[index].state = state
    persist()
  }

  private func updateProgress(_ update: DownloadProgress, taskID: UUID) {
    guard let index = tasks.firstIndex(where: { $0.id == taskID }), !tasks[index].state.isTerminal else {
      return
    }
    if update.isMerging || tasks[index].state == .merging {
      tasks[index].state = .merging
      progressByTaskID[taskID] = nil
      tasks[index].downloadSpeed = nil
      tasks[index].estimatedTimeRemaining = nil
      return
    }
    if let progress = update.fraction, progress.isFinite {
      // A new audio stream or merge output can start at zero before the
      // merger notification arrives. Keep the high-water mark per attempt.
      let previous = progressByTaskID[taskID] ?? 0
      progressByTaskID[taskID] = min(max(progress, previous), 1)
    }
    if let bytes = update.transferredBytes {
      transferredBytesByTaskID[taskID] = bytes
    }
    if update.isLocalTransferMeasurement {
      locallyMeasuredTaskIDs.insert(taskID)
    }
    if let speed = update.speed,
       update.isLocalTransferMeasurement || !locallyMeasuredTaskIDs.contains(taskID) {
      tasks[index].downloadSpeed = speed
    }
    if let eta = update.eta {
      tasks[index].estimatedTimeRemaining = eta
    }
  }

  private func finish(taskID: UUID, state: DownloadTaskState) {
    activeTaskIDs.remove(taskID)
    workers[taskID] = nil
    guard let index = tasks.firstIndex(where: { $0.id == taskID }), !tasks[index].state.isTerminal else {
      scheduleWork()
      return
    }
    tasks[index].state = state
    tasks[index].downloadOrder = nil
    if state != .downloading {
      progressByTaskID[taskID] = nil
      transferredBytesByTaskID[taskID] = nil
      locallyMeasuredTaskIDs.remove(taskID)
      tasks[index].downloadSpeed = nil
      tasks[index].estimatedTimeRemaining = nil
    }
    persist()
    scheduleWork()
  }

  private func persist() {
    let snapshot = tasks
    let previousWorker = persistenceWorker
    persistenceWorker = Task { [weak self, persistence] in
      await previousWorker?.value
      do {
        try await persistence.save(snapshot)
        self?.persistenceError = nil
      } catch {
        self?.persistenceError = error
      }
    }
  }

  public func flushPersistence() async {
    while let worker = persistenceWorker {
      await worker.value
      if worker == persistenceWorker { persistenceWorker = nil }
    }
  }

  public func prepareToQuit(_ application: NSApplication) -> NSApplication.TerminateReply {
    if persistenceError != nil { persist() }
    guard persistenceWorker != nil else { return .terminateNow }
    Task { @MainActor in
      await flushPersistence()
      if let error = persistenceError {
        let alert = NSAlert(error: error)
        alert.messageText = "下载队列未保存 / Download queue not saved"
        alert.addButton(withTitle: "取消退出 / Cancel")
        alert.addButton(withTitle: "仍然退出 / Quit anyway")
        application.reply(toApplicationShouldTerminate: alert.runModal() == .alertSecondButtonReturn)
      } else {
        application.reply(toApplicationShouldTerminate: true)
      }
    }
    return .terminateLater
  }
}

private enum DownloadStoreError: LocalizedError {
  case missingOutputPath
  case destinationUnavailable

  var errorDescription: String? {
    switch self {
    case .missingOutputPath:
      "Download finished without an output file. Check yt-dlp output and try again."
    case .destinationUnavailable:
      "The download destination is no longer authorized or available. Choose an authorized location and try again."
    }
  }
}

extension DownloadTaskState {
  public var isTerminal: Bool {
    switch self {
    case .completed, .failed, .cancelled: true
    case .queued, .inspecting, .ready, .downloading, .merging: false
    }
  }
}
