// SPDX-License-Identifier: Apache-2.0
import Foundation
import NaturalLanguage

public struct DownloadProgress: Equatable, Sendable {
  public var fraction: Double?
  public var speed: String?
  public var eta: String?
  public var transferredBytes: Int64?
  public var isLocalTransferMeasurement: Bool
  public var isMerging: Bool

  public init(
    fraction: Double? = nil,
    speed: String? = nil,
    eta: String? = nil,
    transferredBytes: Int64? = nil,
    isLocalTransferMeasurement: Bool = false,
    isMerging: Bool = false
  ) {
    self.fraction = fraction
    self.speed = speed
    self.eta = eta
    self.transferredBytes = transferredBytes
    self.isLocalTransferMeasurement = isLocalTransferMeasurement
    self.isMerging = isMerging
  }
}

public protocol Downloading: Sendable {
  func inspect(task: DownloadTask) async throws -> DownloadInspection
  func start(
    task: DownloadTask,
    format: DownloadFormat,
    directory: URL,
    progress: @escaping @Sendable (DownloadProgress) async -> Void,
    didStart: @escaping @Sendable () async -> Void,
    didMerge: @escaping @Sendable () async -> Void
  ) async throws -> DownloadResult
  func cancel(taskID: UUID) async
}

public enum DownloaderError: LocalizedError, Sendable, Equatable {
  case taskAlreadyRunning(UUID)
  case processFailed(status: Int32, detail: String?)
  case invalidInspection
  case instagramLimited

  public var errorDescription: String? {
    switch self {
    case .instagramLimited:
      "Instagram HTTP 429: rate limited; retry later."
    case let .taskAlreadyRunning(taskID):
      "A download is already running for task \(taskID.uuidString)."
    case let .processFailed(status, detail):
      if let detail, !detail.isEmpty {
        "yt-dlp exited with status \(status): \(detail)"
      } else {
        "yt-dlp exited with status \(status)."
      }
    case .invalidInspection:
      "yt-dlp returned no usable video metadata. Try the page/video context menu or another supported link."
    }
  }
}

/// A locally installed yt-dlp PO-token provider. All three paths are explicit
/// application-owned locations: the downloader never discovers a provider on
/// PATH and never starts an HTTP listener for it.
public struct YouTubePOProviderConfiguration: Sendable, Equatable {
  public let pluginDirectory: URL
  public let nodeExecutable: URL
  public let serverHome: URL

  public init(pluginDirectory: URL, nodeExecutable: URL, serverHome: URL) {
    self.pluginDirectory = pluginDirectory
    self.nodeExecutable = nodeExecutable
    self.serverHome = serverHome
  }

  static func installed(fileManager: FileManager = .default) -> Self? {
    let roots = [
      Bundle.main.resourceURL?.appendingPathComponent("Tools", isDirectory: true),
      fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("ReeladaCommunity/Tools", isDirectory: true),
    ].compactMap { $0 }

    for root in roots {
      let providerRoot = root.appendingPathComponent("bgutil-ytdlp-pot-provider-1.3.1", isDirectory: true)
      let configuration = Self(
        pluginDirectory: providerRoot.appendingPathComponent("yt-dlp-plugins", isDirectory: true),
        nodeExecutable: root.appendingPathComponent("node-v22.23.2/bin/node", isDirectory: false),
        serverHome: providerRoot.appendingPathComponent("server", isDirectory: true)
      )
      if fileManager.fileExists(atPath: configuration.pluginDirectory.path),
         fileManager.isExecutableFile(atPath: configuration.nodeExecutable.path),
         fileManager.fileExists(atPath: configuration.serverHome.appendingPathComponent("build/generate_once.js").path) {
        return configuration
      }
    }
    return nil
  }
}

public actor DownloaderService: Downloading {
  private let toolchainValidator: any ToolchainValidating
  private let executableLocator: ExecutableLocator
  private let browserCookieSource: BrowserCookieSourceStore
  private let nodeBrowserSessions: (any ScopedCookieFileProviding)?
  private let nodeBrowser: (@MainActor @Sendable (URL) -> NodeLoginBrowser?)?
  private let youtubePOProvider: YouTubePOProviderConfiguration?
  private var activeTaskIDs: Set<UUID> = []
  private var activeProcesses: [UUID: Process] = [:]
  private var instagramResume: Date?
  private let independentInstagram: @MainActor @Sendable () -> Bool
  private let instagramAction: @MainActor @Sendable (URL, URL?) async throws -> URL?
  private static let siteFormatID = "instagram-webkit-mp4"
  private static let browserFormatID = "instagram-browser-auto"

  private func checkCooldown(_ url: URL) throws {
    if url.isInstagramPage, let instagramResume, .now < instagramResume {
      throw DownloaderError.instagramLimited
    }
  }

  private func failure(_ url: URL, status: Int32, detail: String?) -> DownloaderError {
    if url.isInstagramPage, detail?.contains("HTTP Error 429") == true {
      instagramResume = Date().addingTimeInterval(300)
      return .instagramLimited
    }
    return .processFailed(status: status, detail: detail)
  }

  public init(
    toolchainValidator: (any ToolchainValidating)? = nil,
    executableLocator: ExecutableLocator = ExecutableLocator(),
    browserCookieSource: BrowserCookieSourceStore = BrowserCookieSourceStore(),
    nodeBrowserSessions: (any ScopedCookieFileProviding)? = nil,
    nodeBrowser: (@MainActor @Sendable (URL) -> NodeLoginBrowser?)? = nil,
    independentInstagram: @escaping @MainActor @Sendable () -> Bool = { false },
    instagramAction: @escaping @MainActor @Sendable (URL, URL?) async throws -> URL? = { _, _ in throw DownloaderError.invalidInspection },
    youtubePOProvider: YouTubePOProviderConfiguration? = nil
  ) {
    self.executableLocator = executableLocator
    self.toolchainValidator = toolchainValidator ?? ToolchainValidator(executableLocator: executableLocator)
    self.browserCookieSource = browserCookieSource
    self.nodeBrowserSessions = nodeBrowserSessions
    self.nodeBrowser = nodeBrowser
    self.independentInstagram = independentInstagram
    self.instagramAction = instagramAction
    self.youtubePOProvider = youtubePOProvider ?? YouTubePOProviderConfiguration.installed()
  }

  public func inspect(task: DownloadTask) async throws -> DownloadInspection {
    try checkCooldown(task.sourceURL)
    try await toolchainValidator.validate(taskID: task.id)
    return try await withInstagramPolicy(task.sourceURL, deferred: {
      DownloadInspection(title: "Instagram · 需登录 / Sign-in required", formats: [
        DownloadFormat(id: Self.browserFormatID, label: "自动 / Auto", fileExtension: "mp4")
      ])
    }, site: {
      _ = try await self.instagramAction(task.sourceURL, nil)
      return DownloadInspection(title: "Instagram", formats: [
        DownloadFormat(id: Self.siteFormatID, label: "Instagram MP4", fileExtension: "mp4", includesAudio: true)
      ])
    }) { browser, publicOnly in
      try await self.inspect(task: task, browser: browser, publicOnly: publicOnly)
    }
  }

  // Both phases run separate processes. Public Instagram requests need neither
  // the Chrome keychain nor a connected client's session.
  private func withInstagramPolicy<T: Sendable>(_ url: URL,
    deferred: (() -> T)? = nil, requiresBrowser: Bool = false,
    site: () async throws -> T,
    run: (NodeLoginBrowser?, Bool) async throws -> T
  ) async throws -> T {
    let unavailable = DownloaderError.processFailed(status: 1, detail: "请重新选择 Instagram 授权并解析。/ Check Instagram authorization and retry.")
    if url.isInstagramPage, await independentInstagram() {
      guard !requiresBrowser else { throw unavailable }
      do { return try await run(nil, true) }
      catch let DownloaderError.processFailed(status, detail) {
        let message = detail?.lowercased() ?? ""
        guard !message.contains("429"), !message.contains("rate-limit"),
              ["login required", "login is required", "log in to", "requires login", "login_required",
               "only available for registered users"].contains(where: message.contains) else {
          throw DownloaderError.processFailed(status: status, detail: detail)
        }
        try Task.checkCancellation()
        try checkCooldown(url)
        guard await independentInstagram() else { throw CancellationError() }
        return try await site()
      }
    }
    let browser = await nodeBrowser?(url)
    guard url.isInstagramPage, WebsiteSite.match(url) == .instagram, url.port == nil || url.port == 443 else {
      guard !requiresBrowser else { throw unavailable }
      return try await run(browser, false)
    }
    // Do not open the browser twice. A protected post gets an explicit
    // automatic option, not a claim that protected metadata was inspected.
    if !requiresBrowser {
      do { return try await run(nil, true) }
      catch let DownloaderError.processFailed(status, detail) {
        let message = detail?.lowercased() ?? ""
        guard ["login required", "login is required", "log in to", "requires login", "login_required",
               "only available for registered users"].contains(where: message.contains),
              !message.contains("rate-limit"), !message.contains("429"),
              !message.contains("challenge"), !message.contains("checkpoint") else {
          throw DownloaderError.processFailed(status: status, detail: detail)
        }
        try Task.checkCancellation()
        try checkCooldown(url)
      }
    }
    guard !(await independentInstagram()) else { throw unavailable }
    if nodeBrowserSessions != nil {
      guard let browser, await nodeBrowser?(url) == browser else { throw unavailable }
    } else if browserCookieSource.source == .none { throw unavailable }
    if let deferred { return deferred() }
    return try await run(browser, false)
  }

  private func inspect(task: DownloadTask, browser: NodeLoginBrowser?, publicOnly: Bool) async throws -> DownloadInspection {
    let ytDlpURL = try resolvedYtDlpURL()
    let processDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ClipRay-Inspection-\(task.id.uuidString)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: processDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: processDirectory) }
    let process = Process()
    process.executableURL = ytDlpURL
    process.arguments = ["--no-playlist", "--dump-single-json"]
      + (task.sourceURL.isInstagramPage ? ["--dump-pages", "--no-quiet"] : [])
      + (publicOnly ? ["--ignore-config"] : localBrowserCookieArguments(for: task.sourceURL, browser: browser))
      + (!publicOnly && browser == nil ? try nodeBrowserSessionArguments(for: task.sourceURL, processDirectory: processDirectory) : [])
      + youtubeExtractorArguments(for: task.sourceURL)
      + [task.sourceURL.absoluteString]
    let output = Pipe()
    let errorPipe = Pipe()
    process.standardOutput = output
    process.standardError = errorPipe
    activeProcesses[task.id] = process
    defer { activeProcesses[task.id] = nil }

    // Start draining before launch: large --dump-single-json responses can
    // exceed a pipe buffer and otherwise prevent yt-dlp from ever exiting.
    let outputReader = Self.drain(output.fileHandleForReading)
    let errorReader = Self.drain(errorPipe.fileHandleForReading)
    let status: Int32
    do {
      status = try await Self.runAndWait(process, didLaunch: {})
    } catch {
      output.fileHandleForWriting.closeFile()
      errorPipe.fileHandleForWriting.closeFile()
      _ = await outputReader.value
      _ = await errorReader.value
      throw error
    }
    let outputData = await outputReader.value
    let errorData = await errorReader.value
    try Task.checkCancellation()
    guard status == 0 else {
      throw failure(task.sourceURL, status: status, detail: Self.summary(from: errorData))
    }
    return try Self.parseInspection(outputData, instagram: task.sourceURL.isInstagramPage)
  }

  public func start(
    task: DownloadTask,
    format: DownloadFormat,
    directory: URL
  ) async throws -> DownloadResult {
    try await start(
      task: task,
      format: format,
      directory: directory,
      progress: { _ in },
      didStart: {},
      didMerge: {}
    )
  }

  public func start(
    task: DownloadTask,
    format: DownloadFormat,
    directory: URL,
    progress: @escaping @Sendable (DownloadProgress) async -> Void,
    didStart: @escaping @Sendable () async -> Void,
    didMerge: @escaping @Sendable () async -> Void
  ) async throws -> DownloadResult {
    try checkCooldown(task.sourceURL)
    guard activeTaskIDs.insert(task.id).inserted else {
      throw DownloaderError.taskAlreadyRunning(task.id)
    }
    defer { activeTaskIDs.remove(task.id) }

    return try await withTaskCancellationHandler {
      try await download(
        task: task,
        format: format,
        directory: directory,
        progress: progress,
        didStart: didStart,
        didMerge: didMerge
      )
    } onCancel: {
      Task { await self.cancel(taskID: task.id) }
    }
  }

  private func download(
    task: DownloadTask,
    format: DownloadFormat,
    directory: URL,
    progress: @escaping @Sendable (DownloadProgress) async -> Void,
    didStart: @escaping @Sendable () async -> Void,
    didMerge: @escaping @Sendable () async -> Void
  ) async throws -> DownloadResult {
    try await toolchainValidator.validate(taskID: task.id)
    try Task.checkCancellation()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    guard FileManager.default.isWritableFile(atPath: directory.path) else {
      throw CocoaError(.fileWriteNoPermission)
    }

    await didStart()
    func siteDownload() async throws -> DownloadResult {
      guard task.sourceURL.isInstagramPage, task.outputMode == .mergedVideo,
            await independentInstagram(),
            let output = try await instagramAction(task.sourceURL, directory) else {
        throw DownloaderError.processFailed(status: 1, detail: "Instagram 独立下载仅支持站点原视频。/ Original video only.")
      }
      return DownloadResult(outputURL: output)
    }
    if format.id == Self.siteFormatID { return try await siteDownload() }
    return try await withInstagramPolicy(task.sourceURL, requiresBrowser: format.id == Self.browserFormatID, site: siteDownload) { browser, publicOnly in
      let fm = FileManager.default
      let stage = directory.appendingPathComponent(".reelada-\(UUID())", isDirectory: true)
      try fm.createDirectory(at: stage, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: stage) }
      let result = try await self.transfer(task: task, format: format, directory: stage,
        progress: progress, didMerge: didMerge, browser: browser, publicOnly: publicOnly)
      try Task.checkCancellation()
      guard let output = result.outputURL else { return result }
      return try self.publish(output, from: stage, to: directory)
    }
  }

  // Keep the media and its external subtitles under a common, collision-free stem.
  private func publish(_ output: URL, from stage: URL, to directory: URL) throws -> DownloadResult {
    let fm = FileManager.default
    let stem = output.deletingPathExtension().lastPathComponent
    let files = try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent.hasPrefix(stem + ".") }
    guard files.contains(where: { $0.lastPathComponent == output.lastPathComponent }) else {
      throw CocoaError(.fileNoSuchFile)
    }
    var index = 1
    func target(_ file: URL) -> URL {
      let suffix = index == 1 ? "" : " (\(index))"
      return directory.appendingPathComponent(stem + suffix + file.lastPathComponent.dropFirst(stem.count))
    }
    while files.contains(where: { fm.fileExists(atPath: target($0).path) }) { index += 1 }
    for file in files { try fm.moveItem(at: file, to: target(file)) }
    return DownloadResult(outputURL: target(output))
  }

  private func transfer(task: DownloadTask, format: DownloadFormat, directory: URL,
    progress: @escaping @Sendable (DownloadProgress) async -> Void,
    didMerge: @escaping @Sendable () async -> Void, browser: NodeLoginBrowser?, publicOnly: Bool
  ) async throws -> DownloadResult {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ClipRay-\(task.id.uuidString)-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let process = try makeProcess(task: task, format: format, directory: directory,
                                  temporaryDirectory: temporaryDirectory, browser: browser, publicOnly: publicOnly)
    let progressReporter = DownloadProgressReporter(
      streamCount: progressStreamCount(for: task, format: format),
      report: progress,
      didMerge: didMerge
    )
    let localTransferMonitor = LocalTransferMonitor(
      directory: temporaryDirectory,
      outputDirectory: directory,
      sourceMarker: outputSourceMarker(for: task.sourceURL),
      expectedTotalBytes: format.estimatedFileSize,
      report: progress
    )
    let errorHandle = (process.standardError as! Pipe).fileHandleForReading
    let outputHandle = (process.standardOutput as! Pipe).fileHandleForReading
    let outputReaders = ProcessOutputReaders(
      errorHandle: errorHandle,
      outputHandle: outputHandle,
      progressReporter: progressReporter,
      onDestination: { path in await localTransferMonitor.setDestination(path: path) }
    )
    activeProcesses[task.id] = process
    defer { activeProcesses[task.id] = nil }

    await outputReaders.start()
    await localTransferMonitor.start()
    defer { Task { await localTransferMonitor.stop() } }
    let status = try await Self.runAndWait(process, didLaunch: {})
    let outputPath = await outputReaders.waitForCompletion()
    await progressReporter.finish()
    try Task.checkCancellation()

    guard status == 0 else {
      if await outputReaders.subtitleLimited {
        guard Self.canTranslate(task) else { throw Self.subtitleFailure }
        return try await translatedDownload(task, format, directory, temporaryDirectory,
          browser, publicOnly, progress, didMerge)
      }
      throw failure(task.sourceURL, status: status, detail: await outputReaders.errorSummary)
    }
    let output = outputPath.map(URL.init(fileURLWithPath:))
    if task.outputMode == .separateStreams, task.audioNotice == nil {
      guard let output, output.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path
      else { throw CocoaError(.fileNoSuchFile) }
      // A site may only offer a muxed rendition. Split the actual selected
      // rendition without re-encoding, preserving the video/subtitle basename.
      let video = directory.appendingPathComponent("\(UUID()).\(output.pathExtension)")
      let audio = output.deletingPathExtension().appendingPathExtension("mka")
      _ = try await mediaProcess(task.id, resolvedFfmpegURL(), [
        "-nostdin", "-n", "-i", output.path,
        "-map", "0:v:0", "-c:v", "copy", video.path,
        "-map", "0:a:0", "-c:a", "copy", audio.path
      ], failure: .processFailed(status: 1, detail: "无法分离音视频。/ Could not separate audio and video."))
      try FileManager.default.removeItem(at: output)
      try FileManager.default.moveItem(at: video, to: output)
    }
    if !subtitlesForDownload(task: task).isEmpty && subtitleOutputForDownload(task: task) == .embedded {
      guard let output else { throw Self.subtitleFailure }
      try await verifyCaptions(task, output)
    }
    return DownloadResult(outputURL: output)
  }

  static func canTranslate(_ task: DownloadTask) -> Bool {
    WebsiteSite.match(task.sourceURL) == .youtube && task.outputMode == .mergedVideo &&
      task.subtitleOutput == .embedded && task.selectedSubtitleIDs == ["automatic:zh-Hans"] &&
      task.availableSubtitles.contains { $0.id == "automatic:en-orig" }
  }

  private static let subtitleFailure = DownloaderError.processFailed(status: 1,
    detail: "未能获取或内嵌所选字幕，请稍后重试或更换字幕。/ Selected subtitles unavailable.")

  private func captionProcess(_ id: UUID, _ tool: URL, _ args: [String]) async throws -> Data {
    try await mediaProcess(id, tool, args, failure: Self.subtitleFailure)
  }

  private func mediaProcess(_ id: UUID, _ tool: URL, _ args: [String], failure: DownloaderError) async throws -> Data {
    try Task.checkCancellation()
    let process = Process(), pipe = Pipe()
    process.executableURL = tool
    process.arguments = args
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    activeProcesses[id] = process
    defer { activeProcesses[id] = nil }
    let reader = Self.drain(pipe.fileHandleForReading)
    defer { try? pipe.fileHandleForWriting.close() }
    let status = try await Self.runAndWait(process, didLaunch: {})
    try Task.checkCancellation()
    guard status == 0 else { throw failure }
    return await reader.value
  }

  private func verifyCaptions(_ task: DownloadTask, _ output: URL) async throws {
    let codes = Set(task.selectedSubtitles.map(\.languageCode)).sorted()
    var candidates: [[String]] = []
    let ffmpeg = try resolvedFfmpegURL()
    let input = ["-nostdin", "-v", "error", "-i", output.path]
    for i in codes.indices {
      // SRT drops language tags. Read the same stream's metadata separately;
      // yt-dlp may mux streams in a different order than the selection.
      let metadata = try await captionProcess(task.id, ffmpeg, input +
        ["-map_metadata", "0:s:s:\(i)", "-f", "ffmetadata", "pipe:1"])
      let tag = String(decoding: metadata, as: UTF8.self).lowercased().split(whereSeparator: \.isNewline)
        .first { $0.hasPrefix("language=") }.map { String($0.dropFirst("language=".count)) }
      let bytes = try await captionProcess(task.id, ffmpeg, input +
        ["-map", "0:s:\(i)", "-f", "srt", "pipe:1"])
      let text = Self.captionText(String(decoding: bytes, as: UTF8.self))
      guard !text.isEmpty else { throw Self.subtitleFailure }
      candidates.append(codes.filter { Self.matchesCaption($0, tag: tag, text: text) })
    }
    // Reassign ambiguous tracks when a later stream needs their only match.
    var assigned: [String: Int] = [:]
    func match(_ track: Int, visited: inout Set<String>) -> Bool {
      for code in candidates[track] where visited.insert(code).inserted {
        if let previous = assigned[code], !match(previous, visited: &visited) { continue }
        assigned[code] = track
        return true
      }
      return false
    }
    for track in candidates.indices {
      var visited = Set<String>()
      guard match(track, visited: &visited) else { throw Self.subtitleFailure }
    }
  }

  private static func captionText(_ srt: String) -> String {
    let timestamp = #"\d{2,}:[0-5]\d:[0-5]\d,\d{3}"#
    let timing = "^\(timestamp) --> \(timestamp)$"
    var sample = ""
    for cue in srt.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n") {
      let lines = cue.split(separator: "\n")
      guard lines.count >= 3, Int(lines[0]) != nil,
            lines[1].range(of: timing, options: .regularExpression) != nil else { continue }
      sample += lines.dropFirst(2).joined(separator: " ") + " "
      if sample.utf8.count >= 8192 { break }
    }
    return sample.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func matchesCaption(_ code: String, tag: String?, text: String) -> Bool {
    func language(_ value: String) -> String {
      let locale = Locale(identifier: value)
      if #available(macOS 13, *) {
        return locale.language.languageCode?.identifier ?? value.lowercased()
      } else {
        return locale.languageCode ?? value.lowercased()
      }
    }
    let expected = language(code)
    if let tag, !tag.isEmpty, tag != "und" {
      guard language(tag) == expected else { return false }
      if text.count >= 8 {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let guess = recognizer.languageHypotheses(withMaximum: 1).first,
           guess.value >= (text.count < 40 ? 0.99 : 0.95),
           language(guess.key.rawValue) != expected { return false }
      }
    } else {
      guard let detected = NLLanguageRecognizer.dominantLanguage(for: text),
            language(detected.rawValue) == expected else { return false }
    }
    switch expected {
    case "en":
      return text.range(of: "[A-Za-z]", options: .regularExpression) != nil
    case "zh":
      guard text.range(of: #"\p{Han}"#, options: .regularExpression) != nil else { return false }
      let script = code.lowercased()
      guard script.hasPrefix("zh-hans") || script.hasPrefix("zh-hant") else { return true }
      let simplified = script.hasPrefix("zh-hans")
      if tag?.hasPrefix(simplified ? "zh-hant" : "zh-hans") == true { return false }
      let transform = StringTransform("Traditional-Simplified")
      // Shared characters give no script evidence. Compare the number of
      // distinctive characters so an occasional proper noun is harmless.
      func changes(reverse: Bool) -> Int {
        let converted = text.applyingTransform(transform, reverse: reverse) ?? text
        return zip(text, converted).filter { $0 != $1 }.count
      }
      return changes(reverse: simplified) >= changes(reverse: !simplified)
    default:
      return true
    }
  }

  private func translatedDownload(_ task: DownloadTask, _ format: DownloadFormat,
    _ directory: URL, _ scratch: URL, _ browser: NodeLoginBrowser?, _ publicOnly: Bool,
    _ progress: @escaping @Sendable (DownloadProgress) async -> Void,
    _ didMerge: @escaping @Sendable () async -> Void) async throws -> DownloadResult {
    let fm = FileManager.default
    guard let helper = Bundle.main.resourceURL?.appendingPathComponent("Tools/translate_srt.py"),
          fm.fileExists(atPath: helper.path),
          let root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ReeladaCommunity/Tools/en-zh"), fm.fileExists(atPath: root.path)
    else { throw Self.subtitleFailure }
    let ffmpeg = try resolvedFfmpegURL()
    let en = scratch.appendingPathComponent("source.en-orig.srt")
    let zh = scratch.appendingPathComponent("translated.srt")
    var args = ["--no-playlist", "--skip-download", "--write-auto-subs",
      "--sub-langs", "en-orig", "--convert-subs", "srt", "--ffmpeg-location", ffmpeg.path,
      "-o", scratch.appendingPathComponent("source.%(ext)s").path]
    if publicOnly { args += ["--ignore-config"] }
    if !publicOnly {
      args += localBrowserCookieArguments(for: task.sourceURL, browser: browser)
      if browser == nil { args += try nodeBrowserSessionArguments(for: task.sourceURL, processDirectory: scratch) }
    }
    args += youtubeExtractorArguments(for: task.sourceURL)
    _ = try await captionProcess(task.id, resolvedYtDlpURL(), args + [task.sourceURL.absoluteString])
    _ = try await captionProcess(task.id, URL(fileURLWithPath: "/usr/bin/python3"),
      ["-IS", helper.path, en.path, zh.path, root.path])

    // Keep existing user files intact until a verified replacement is ready.
    let stage = directory.appendingPathComponent(".reelada-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: stage, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: stage) }
    var media = task
    media.selectedSubtitleIDs = []
    media.selectedSubtitleID = nil
    let result = try await transfer(task: media, format: format, directory: stage,
      progress: progress, didMerge: didMerge, browser: browser, publicOnly: publicOnly)
    guard let raw = result.outputURL else { throw Self.subtitleFailure }
    let muxed = stage.appendingPathComponent("captioned.mp4")
    _ = try await captionProcess(task.id, ffmpeg, ["-nostdin", "-n", "-i", raw.path,
      "-i", zh.path, "-map", "0:v:0", "-map", "0:a:0", "-map", "1:s:0", "-c", "copy",
      "-c:s", "mov_text", "-metadata:s:s:0", "language=zho", "-metadata:s:s:0",
      "handler_name=简体中文（本地机器翻译）", muxed.path])
    try await verifyCaptions(task, muxed)
    var target = directory.appendingPathComponent(raw.deletingPathExtension().lastPathComponent + ".mp4")
    if fm.fileExists(atPath: target.path) {
      target = directory.appendingPathComponent(raw.deletingPathExtension().lastPathComponent + " \(task.id).mp4")
    }
    try fm.moveItem(at: muxed, to: target)
    return DownloadResult(outputURL: target)
  }

  public func cancel(taskID: UUID) async {
    await toolchainValidator.cancel(taskID: taskID)
    guard let process = activeProcesses[taskID] else { return }
    ProcessTree.terminate(process)
  }

  private func makeProcess(
    task: DownloadTask,
    format: DownloadFormat,
    directory: URL,
    temporaryDirectory: URL,
    browser: NodeLoginBrowser?, publicOnly: Bool
  ) throws -> Process {
    let ffmpegURL = try resolvedFfmpegURL()
    let process = Process()
    process.executableURL = try resolvedYtDlpURL()
    var arguments = [
      "--no-playlist",
      "--newline",
      "--progress",
      "--progress-delta", "0.1",
      "--socket-timeout", "30",
      "--retries", "20",
      "--fragment-retries", "20",
      "--retry-sleep", "http:exp=1:20",
      "--retry-sleep", "fragment:exp=1:20",
      "--concurrent-fragments", "4",
      "--ffmpeg-location", ffmpegURL.path,
      "--progress-template", "download:progress:%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s|%(progress.filename)s",
      "--progress-template", "postprocess:clipray:pp:%(progress.postprocessor)s",
      "--print", "before_dl:clipray:destination:%(filepath)s",
      "--print", "after_move:%(filepath)s",
    ] + outputModeArguments(for: task)
      + [
      "-f", formatSelection(for: task, format: format),
      "--paths", "temp:\(temporaryDirectory.path)",
      "--output", outputTemplate(in: directory, for: task.outputMode),
    ]
    arguments += subtitleArguments(
      for: subtitlesForDownload(task: task),
      output: subtitleOutputForDownload(task: task)
    )
    arguments += publicOnly ? ["--ignore-config"] : localBrowserCookieArguments(for: task.sourceURL, browser: browser)
    if !publicOnly && browser == nil { arguments += try nodeBrowserSessionArguments(for: task.sourceURL, processDirectory: temporaryDirectory) }
    arguments += youtubeExtractorArguments(for: task.sourceURL)
    if task.sourceURL.isInstagramPage {
      arguments += ["--retries", "0", "--fragment-retries", "1", "--concurrent-fragments", "1"]
    }
    arguments += [task.sourceURL.absoluteString]
    process.arguments = arguments
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    return process
  }

  private func resolvedYtDlpURL() throws -> URL {
    guard let executableURL = executableLocator.executableURL(named: "yt-dlp") else {
      throw ToolchainValidationError.unavailable(command: "yt-dlp")
    }
    return executableURL
  }

  private func resolvedFfmpegURL() throws -> URL {
    guard let executableURL = executableLocator.executableURL(named: "ffmpeg") else {
      throw ToolchainValidationError.unavailable(command: "ffmpeg")
    }
    return executableURL
  }

  private func outputTemplate(in directory: URL, for mode: DownloadOutputMode) -> String {
    let filename = switch mode {
    case .separateStreams: "%(title)s [%(id)s].%(format_id)s.%(ext)s"
    case .mergedVideo, .audioOnly: "%(title)s [%(id)s].%(ext)s"
    }
    return directory.appendingPathComponent(filename).path
  }

  private func formatSelection(for task: DownloadTask, format: DownloadFormat) -> String {
    if task.outputMode == .audioOnly {
      if let track = task.selectedAudioTrackID, !track.isEmpty { return track }
      return "bestaudio/best"
    }
    if format.id == Self.browserFormatID {
      return "bv*+ba/b"
    }
    // Some sources expose only muxed formats. The inspection
    // fallback must not force a separate bestvideo+bestaudio pair that the
    // client does not advertise.
    if format.id == "bestvideo[ext=mp4]" {
      return "best[ext=mp4]/best"
    }
    if task.audioNotice != nil { return format.id }
    if format.includesAudio == true {
      return "\(format.id)/best[ext=mp4]/best"
    }
    if let audioTrackID = task.selectedAudioTrackID, !audioTrackID.isEmpty {
      return "\(format.id)+\(audioTrackID)"
    }
    let preferredAudio = "(bestaudio[language_preference>0]/bestaudio)"
    return "\(format.id)+\(preferredAudio)/bestvideo[ext=mp4]+\(preferredAudio)/best[ext=mp4]"
  }

  private func outputModeArguments(for task: DownloadTask) -> [String] {
    switch task.outputMode {
    case .mergedVideo:
      return ["--merge-output-format", "mp4"]
    case .separateStreams:
      return []
    case .audioOnly:
      guard task.audioOutputFormat != .original else { return ["--extract-audio"] }
      return ["--extract-audio", "--audio-format", task.audioOutputFormat.rawValue]
    }
  }

  private func subtitlesForDownload(task: DownloadTask) -> [DownloadSubtitle] {
    task.outputMode == .audioOnly ? [] : task.selectedSubtitles
  }

  private func subtitleOutputForDownload(task: DownloadTask) -> SubtitleOutput {
    task.outputMode == .separateStreams ? .externalSRT : task.subtitleOutput
  }

  private func progressStreamCount(for task: DownloadTask, format: DownloadFormat) -> Int {
    if task.audioNotice != nil || task.outputMode == .audioOnly || format.includesAudio == true { return 1 }
    return 2
  }

  private func outputSourceMarker(for url: URL) -> String? {
    let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    if let videoID = components?.queryItems?.first(where: { $0.name == "v" })?.value, !videoID.isEmpty {
      return "[\(videoID)]"
    }
    if url.host?.lowercased().contains("youtu.be") == true,
       let videoID = url.pathComponents.last, videoID != "/", !videoID.isEmpty {
      return "[\(videoID)]"
    }
    if let viewKey = components?.queryItems?.first(where: { $0.name == "viewkey" })?.value, !viewKey.isEmpty {
      return "[\(viewKey)]"
    }
    if let statusIndex = url.pathComponents.firstIndex(of: "status"),
       url.pathComponents.indices.contains(statusIndex + 1) {
      return "[\(url.pathComponents[statusIndex + 1])]"
    }
    return nil
  }

  private func localBrowserCookieArguments(for sourceURL: URL, browser: NodeLoginBrowser?) -> [String] {
    guard let site = WebsiteSite.match(sourceURL), sourceURL.port == nil || sourceURL.port == 443 else {
      return ["--ignore-config"]
    }
    // Never inherit cookies, output paths or hooks from the user’s CLI configuration.
    let base = ["--ignore-config"]
    let source: BrowserCookieSource
    if nodeBrowserSessions != nil {
      source = browser.flatMap { BrowserCookieSource(rawValue: $0.rawValue) } ?? .none
    } else {
      switch site {
      case .youtube: source = browserCookieSource.usesChromeYouTubeSession ? .chrome : .none
      case .instagram, .x: source = browserCookieSource.source
      default: source = .none
      }
    }
    return source == .none ? base : base + ["--cookies-from-browser", source.rawValue]
  }

  /// Keep inspection and download on yt-dlp's default clients. Pinning a
  /// client list can hide adaptive video, audio tracks and subtitles.
  private func youtubeExtractorArguments(for sourceURL: URL) -> [String] {
    guard isYouTubeURL(sourceURL), let youtubePOProvider else { return [] }
    return [
      "--plugin-dirs", youtubePOProvider.pluginDirectory.path,
      "--js-runtimes", "node:\(youtubePOProvider.nodeExecutable.path)",
      "--extractor-args",
      "youtubepot-bgutilscript:server_home=\(youtubePOProvider.serverHome.path)",
    ]
  }

  /// Node sessions are short-lived in-memory data from an authorized LAN peer.
  /// yt-dlp receives them only for the lifetime of this child process.
  private func nodeBrowserSessionArguments(for sourceURL: URL, processDirectory: URL) throws -> [String] {
    guard WebsiteSite.match(sourceURL) == .youtube else { return [] }
    guard let contents = nodeBrowserSessions?.cookieFileContents(for: sourceURL) else { return [] }
    let cookieFile = processDirectory.appendingPathComponent("node-browser-cookies-\(UUID().uuidString).txt")
    guard FileManager.default.createFile(
      atPath: cookieFile.path,
      contents: contents,
      attributes: [.posixPermissions: 0o600]
    ) else {
      throw CocoaError(.fileWriteUnknown)
    }
    return ["--cookies", cookieFile.path]
  }


  private func isYouTubeURL(_ sourceURL: URL) -> Bool {
    guard let host = sourceURL.host?.lowercased() else { return false }
    return host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be"
  }

  private func subtitleArguments(for subtitles: [DownloadSubtitle], output: SubtitleOutput) -> [String] {
    guard !subtitles.isEmpty else { return [] }
    let languageCodes = subtitles.map(\.languageCode).joined(separator: ",")
    // A video alone is not a successful result when subtitles were requested.
    var arguments = [
      "--abort-on-error",
      "--sub-langs", languageCodes,
      "--convert-subs", "srt",
    ]
    if subtitles.contains(where: { !$0.isAutomatic }) {
      arguments.insert("--write-subs", at: 0)
    }
    if subtitles.contains(where: \.isAutomatic) {
      arguments.insert("--write-auto-subs", at: 0)
    }
    if output == .embedded {
      arguments.append("--embed-subs")
    }
    return arguments
  }

  static func parseInspection(_ output: Data, instagram: Bool = false) throws -> DownloadInspection {
    let lines = instagram ? output.split(separator: 10) : []
    let data = lines.last(where: { $0.first == 123 }).map { Data($0) } ?? output
    struct Response: Decodable {
      struct Format: Decodable {
        let formatID: String
        let formatNote: String?
        let height: Int?
        let ext: String?
        let videoCodec: String?
        let audioCodec: String?
        let language: String?
        let languagePreference: Int?
        let audioBitrate: Double?
        let fileSize: Int64?
        let approximateFileSize: Int64?

        enum CodingKeys: String, CodingKey {
          case formatID = "format_id", formatNote = "format_note", height, ext
          case videoCodec = "vcodec"
          case audioCodec = "acodec"
          case language
          case languagePreference = "language_preference"
          case audioBitrate = "abr"
          case fileSize = "filesize"
          case approximateFileSize = "filesize_approx"
        }
      }
      struct Subtitle: Decodable {
        let name: String?
      }
      let id: String?
      let title: String?
      let thumbnail: String?
      let formats: [Format]?
      let subtitles: [String: [Subtitle]]?
      let automaticCaptions: [String: [Subtitle]]?

      enum CodingKeys: String, CodingKey {
        case id, title, thumbnail, formats, subtitles
        case automaticCaptions = "automatic_captions"
      }
    }
    let response = try JSONDecoder().decode(Response.self, from: data)
    struct AudioCandidate {
      let id: String
      let languageCode: String
      let languagePreference: Int
      let bitrate: Double
    }
    let audioCandidates = (response.formats ?? []).compactMap { format -> AudioCandidate? in
      guard format.videoCodec == "none",
            let audioCodec = format.audioCodec, audioCodec != "none",
            let languageCode = format.language?.trimmingCharacters(in: .whitespacesAndNewlines), !languageCode.isEmpty else {
        return nil
      }
      return AudioCandidate(
        id: format.formatID,
        languageCode: languageCode,
        languagePreference: format.languagePreference ?? 0,
        bitrate: format.audioBitrate ?? 0
      )
    }
    let audioTracks = Dictionary(grouping: audioCandidates, by: \.languageCode)
      .values
      .compactMap { candidates in
        candidates.sorted {
          if $0.languagePreference != $1.languagePreference {
            return $0.languagePreference > $1.languagePreference
          }
          return $0.bitrate > $1.bitrate
        }.first
      }
      .map { candidate in
        DownloadAudioTrack(
          id: candidate.id,
          languageCode: candidate.languageCode,
          isOriginal: candidate.languagePreference > 0
        )
      }
      .sorted {
        if $0.isOriginal != $1.isOriginal { return $0.isOriginal }
        return $0.languageCode.localizedStandardCompare($1.languageCode) == .orderedAscending
      }
    let sourceFormats = response.formats ?? []
    let hasSeparateVideoStream = sourceFormats.contains { format in
      format.videoCodec != nil && format.videoCodec != "none" && format.audioCodec == "none"
    }
    let shouldRequireSelectableAudioTrack = audioTracks.count > 1 && hasSeparateVideoStream
    let formats = sourceFormats.compactMap { format -> DownloadFormat? in
      guard let ext = format.ext?.lowercased(), ["mp4", "webm"].contains(ext),
            let height = format.height, height > 0,
            let videoCodec = format.videoCodec, videoCodec != "none" else { return nil }
      let label = format.formatNote == "DASH video" ? "\(height)p \(ext.uppercased())" : (format.formatNote ?? "\(height)p MP4")
      let includesAudio = format.audioCodec != nil && format.audioCodec != "none"
      guard !shouldRequireSelectableAudioTrack || !includesAudio else { return nil }
      return DownloadFormat(
        id: format.formatID,
        label: label,
        fileExtension: ext,
        includesAudio: includesAudio,
        estimatedFileSize: format.fileSize ?? format.approximateFileSize
      )
    }
    let distinctFormats = Dictionary(formats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values
      .sorted { $0.label.localizedStandardCompare($1.label) == .orderedDescending }
    func subtitles(from source: [String: [Response.Subtitle]]?, automatic: Bool) -> [DownloadSubtitle] {
      (source ?? [:]).keys.sorted().map { languageCode in
        let name = source?[languageCode]?.first?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return DownloadSubtitle(
          id: "\(automatic ? "automatic" : "manual"):\(languageCode)",
          languageCode: languageCode,
          label: name?.isEmpty == false ? name! : languageCode,
          isAutomatic: automatic
        )
      }
    }
    let availableSubtitles = subtitles(from: response.subtitles, automatic: false)
      + subtitles(from: response.automaticCaptions, automatic: true)
    guard let title = response.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
      throw DownloaderError.invalidInspection
    }
    let thumbnailURL: URL?
    if let thumbnail = response.thumbnail,
       let url = URL(string: thumbnail),
       let scheme = url.scheme?.lowercased(),
       scheme == "https" || scheme == "http" {
      thumbnailURL = url
    } else {
      thumbnailURL = nil
    }
    return DownloadInspection(
      title: title,
      formats: Array(distinctFormats),
      thumbnailURL: thumbnailURL,
      subtitles: availableSubtitles,
      audioTracks: audioTracks,
      audioNotice: !formats.isEmpty && sourceFormats.allSatisfy({ $0.audioCodec == "none" })
        ? AudioNotice.classify(lines: lines, id: response.id) : nil
    )
  }

  nonisolated static func summary(from data: Data) -> String? {
    if data.range(of: Data("HTTP Error 429".utf8)) != nil { return "HTTP Error 429" }
    let text = String(decoding: data, as: UTF8.self)
      .split(separator: "\n")
      .last
      .map(String.init)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return text?.isEmpty == false ? text : nil
  }

  private nonisolated static func drain(_ handle: FileHandle) -> Task<Data, Never> {
    Task.detached {
      (try? handle.readToEnd()) ?? Data()
    }
  }

  private static func runAndWait(
    _ process: Process,
    didLaunch: @escaping @Sendable () -> Void
  ) async throws -> Int32 {
    try await withCheckedThrowingContinuation { continuation in
      process.terminationHandler = { completedProcess in
        continuation.resume(returning: completedProcess.terminationStatus)
      }
      guard !Task.isCancelled else {
        continuation.resume(throwing: CancellationError())
        return
      }
      do {
        try process.run()
        didLaunch()
      } catch {
        continuation.resume(throwing: error)
      }
    }
  }
}

private actor DownloadProgressReporter {
  private let report: @Sendable (DownloadProgress) async -> Void
  private let didMerge: @Sendable () async -> Void
  private var composer: DownloadProgressComposer
  private var pendingText = [false: "", true: ""]
  private var reportedMerge = false

  public init(
    streamCount: Int,
    report: @escaping @Sendable (DownloadProgress) async -> Void,
    didMerge: @escaping @Sendable () async -> Void
  ) {
    composer = DownloadProgressComposer(streamCount: streamCount)
    self.report = report
    self.didMerge = didMerge
  }

  func append(_ data: Data, stderr: Bool = false) async {
    let text = (pendingText[stderr] ?? "") + String(decoding: data, as: UTF8.self)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    pendingText[stderr] = String(lines.last ?? "")
    for line in lines.dropLast() { await report(line) }
  }

  func finish() async {
    for text in pendingText.values { await report(text) }
    pendingText.removeAll()
  }

  private func report<S: StringProtocol>(_ line: S) async {
    let string = String(line)
    let postProcessingMarkers = [
      "clipray:pp:Merger", "clipray:pp:VideoRemuxer", "clipray:pp:EmbedSubtitle",
      "clipray:pp:FFmpegMerger", "clipray:pp:FFmpegVideoRemuxer", "clipray:pp:FFmpegEmbedSubtitle",
      "[Merger]",
      "[VideoRemuxer]",
      "[EmbedSubtitle]",
      "[Metadata]",
      "[Fixup",
    ]
    if postProcessingMarkers.contains(where: { string.localizedCaseInsensitiveContains($0) }) && !reportedMerge {
      reportedMerge = true
      composer.beginPostProcessing()
      await didMerge()
      await report(.init(isMerging: true))
    }
    guard !composer.isPostProcessing else { return }
    if let progress = DownloadProgressParser.parse(string) {
      await report(composer.combine(progress))
    }
  }
}

private actor ProcessOutputReaders {
  private let errorHandle: FileHandle
  private let outputHandle: FileHandle
  private let progressReporter: DownloadProgressReporter
  private let onDestination: @Sendable (String) async -> Void
  private var errorReader: Task<Void, Never>?
  private var outputReader: Task<Void, Never>?
  private var errorText = ""
  private var pendingOutputText = ""
  private var outputPath: String?

  public init(
    errorHandle: FileHandle,
    outputHandle: FileHandle,
    progressReporter: DownloadProgressReporter,
    onDestination: @escaping @Sendable (String) async -> Void
  ) {
    self.errorHandle = errorHandle
    self.outputHandle = outputHandle
    self.progressReporter = progressReporter
    self.onDestination = onDestination
  }

  // Never block this actor (or Swift's cooperative pool) waiting for one
  // pipe while the child is blocked writing to the other.
  private nonisolated static func readChunk(_ handle: FileHandle) async -> Data {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        continuation.resume(returning: handle.availableData)
      }
    }
  }

  func start() {
    errorReader = Task { [errorHandle, progressReporter] in
      while true {
        let data = await Self.readChunk(errorHandle)
        guard !data.isEmpty else { return }
        self.appendError(data)
        await progressReporter.append(data, stderr: true)
      }
    }
    outputReader = Task { [outputHandle, progressReporter] in
      while true {
        let data = await Self.readChunk(outputHandle)
        guard !data.isEmpty else { return }
        // yt-dlp writes download progress to stdout (not stderr) when using
        // --progress-template. Keep destination parsing below and send this
        // stream through the same structured progress parser as stderr.
        await progressReporter.append(data)
        await self.appendOutput(data)
      }
    }
  }

  func waitForCompletion() async -> String? {
    await errorReader?.value
    await outputReader?.value
    return outputPath
  }

  var errorSummary: String? {
    DownloaderService.summary(from: Data(errorText.utf8))
  }

  private func appendError(_ data: Data) {
    if data.isEmpty { return }
    let combined = errorText + String(decoding: data, as: UTF8.self)
    if combined.contains("HTTP Error 429") {
      if combined.contains("Unable to download video subtitles") { subtitleLimited = true }
      errorText = "HTTP Error 429"
    } else {
      errorText = String(combined.suffix(8_192))
    }
  }

  private(set) var subtitleLimited = false

  private func appendOutput(_ data: Data) async {
    pendingOutputText += String(decoding: data, as: UTF8.self)
    let lines = pendingOutputText.split(separator: "\n", omittingEmptySubsequences: false)
    pendingOutputText = String(lines.last ?? "")
    for line in lines.dropLast() {
      if let range = line.range(of: "clipray:destination:") {
        await onDestination(String(line[range.upperBound...]))
      }
      if line.hasPrefix("/") {
        outputPath = String(line)
      }
    }
  }
}
