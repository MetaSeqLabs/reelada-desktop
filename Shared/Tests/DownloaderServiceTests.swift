// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation
import XCTest
@testable import ClipRayCore

final class DownloaderServiceTests: XCTestCase {
  func testMuxedOnlyDownloadModesAndRepeatIsolation() async throws {
    let tools = ExecutableLocator()
    guard let downloader = tools.executableURL(named: "yt-dlp"),
          let encoder = tools.executableURL(named: "ffmpeg"),
          let probe = tools.executableURL(named: "ffprobe") else {
      throw XCTSkip("Local media integration requires yt-dlp, ffmpeg and ffprobe")
    }
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    func run(_ tool: URL, _ args: [String]) throws -> String {
      let p = Process(), pipe = Pipe()
      p.executableURL = tool
      p.arguments = args
      p.standardOutput = pipe
      try p.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      p.waitUntilExit()
      XCTAssertEqual(p.terminationStatus, 0)
      return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func streams(_ url: URL) throws -> String {
      try run(probe, ["-v", "error", "-show_entries", "stream=codec_type", "-of", "csv=p=0", url.path])
    }
    let clip = folder.appendingPathComponent("clip.mp4")
    _ = try run(encoder, ["-v", "error", "-f", "lavfi", "-i", "color=s=64x64",
      "-f", "lavfi", "-i", "sine", "-t", "0.2", "-c:v", "mpeg4", "-c:a", "aac", clip.path])
    let wrapper = folder.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nexec \"\(downloader.path)\" --ignore-config --enable-file-urls \"$@\"\n"
      .write(to: wrapper, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(),
      executableLocator: ExecutableLocator(bundledToolsDirectory: folder))
    @Sendable func download(_ mode: DownloadOutputMode, into dir: URL) async throws -> URL {
      let task = DownloadTask(sourceURL: clip, outputMode: mode)
      let result = try await service.start(task: task,
        format: DownloadFormat(id: "mp4", label: "test", fileExtension: "mp4", includesAudio: true),
        directory: dir)
      return try XCTUnwrap(result.outputURL)
    }
    let merged = folder.appendingPathComponent("merged")
    let first = try await download(.mergedVideo, into: merged)
    try Data("existing".utf8).write(to: first)
    async let second = download(.mergedVideo, into: merged)
    async let third = download(.mergedVideo, into: merged)
    let paths = try await [first, second, third]
    XCTAssertEqual(Set(paths).count, 3)
    XCTAssertEqual(try Data(contentsOf: first), Data("existing".utf8))
    do {
      let audio = try await download(.audioOnly, into: folder.appendingPathComponent("audio"))
      XCTAssertEqual(try streams(audio), "audio")
    } catch { XCTFail("Audio extraction: \(error)") }
    let separate = folder.appendingPathComponent("separate")
    let video = try await download(.separateStreams, into: separate)
    XCTAssertEqual(try streams(video), "video")
    let files = try fm.contentsOfDirectory(at: separate, includingPropertiesForKeys: nil)
    XCTAssertEqual(try files.map(streams).sorted(), ["audio", "video"])
  }

  func testAudioNotice() throws {
    func inspect(_ flag: String, post: String = "video", audio: Bool = false) throws -> DownloadInspection {
      let media = #"<script>{"data":{"xig_polaris_media":{"if_not_gated_logged_out":{"code":"\#(post)","has_audio":false,"clips_metadata":{"music_info":{"music_consumption_info":{\#(flag)}}}}}}}</script>"#
      let extra = audio ? #",{"format_id":"a","acodec":"mp4a","vcodec":"none"}"# : ""
      let json = #"{"id":"video","title":"Example","formats":[{"format_id":"v","height":720,"ext":"mp4","vcodec":"vp9","acodec":"none"}\#(extra)]}"#
      return try DownloaderService.parseInspection(Data((Data(media.utf8).base64EncodedString() + "\n" + json).utf8), instagram: true)
    }
    let restricted = #""should_mute_audio":true,"should_mute_audio_reason":"licensing changes""#
    XCTAssertEqual(try inspect(restricted).audioNotice, .copyright)
    XCTAssertEqual(try inspect(restricted, post: "other").audioNotice, .unknown)
    XCTAssertEqual(try inspect("").audioNotice, .unknown)
    XCTAssertEqual(try inspect(#""should_mute_audio":false"#).audioNotice, .originalSilent)
    XCTAssertNil(try inspect("", audio: true).audioNotice)
  }

  @MainActor func testIndependentInstagram() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tool = folder.appendingPathComponent("yt-dlp")
    let args = folder.appendingPathComponent("calls")
    let script = """
    #!/bin/sh
    echo "$*" >> "\(args.path)"
    case "$*" in
      */limited/*) echo 'HTTP Error 429' >&2; echo 'Login required' >&2 ;;
      *) echo 'ERROR: Login required' >&2 ;;
    esac
    exit 1
    """
    try script.write(to: tool, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    try FileManager.default.copyItem(at: tool, to: folder.appendingPathComponent("ffmpeg"))
    var requests = [URL?]()
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(),
      executableLocator: ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [folder]),
      nodeBrowserSessions: FixtureSession(), nodeBrowser: { _ in .chrome },
      independentInstagram: { true }, instagramAction: { _, directory in
        requests.append(directory)
        return directory?.appendingPathComponent("reel.mp4")
      })
    let task = DownloadTask(sourceURL: URL(string: "https://www.instagram.com/reel/private/")!)
    let inspection = try await service.inspect(task: task)
    let result = try await service.start(task: task, format: XCTUnwrap(inspection.formats.first), directory: folder)
    XCTAssertEqual(result.outputURL?.lastPathComponent, "reel.mp4")
    let limited = DownloadTask(sourceURL: URL(string: "https://www.instagram.com/reel/limited/")!)
    do {
      _ = try await service.start(task: limited, format: DownloadFormat(id: "18", label: "MP4", fileExtension: "mp4"), directory: folder)
      XCTFail("429 must not fall back")
    } catch { XCTAssertEqual(error as? DownloaderError, .instagramLimited) }
    XCTAssertEqual(DownloaderService.summary(from: Data("HTTP Error 429\nLogin required".utf8)), "HTTP Error 429")
    XCTAssertEqual(requests, [nil, folder])
    let calls = try String(contentsOf: args, encoding: .utf8)
    XCTAssertFalse(calls.contains("--cookies"))
    XCTAssertEqual(calls.split(separator: "\n").count, 2)
    XCTAssertTrue(calls.contains("--ignore-config"))
  }

  func testInstagramReelRateLimitStopsRepeatedRequests() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let tool = dir.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\necho 'ERROR: [Instagram] HTTP Error 429: Too Many Requests' >&2\nexit 1".write(to: tool, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(),
      executableLocator: ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [dir]))
    for id in ["one","two"] {
      do {
        _ = try await service.inspect(task: DownloadTask(sourceURL: URL(string:"https://www.instagram.com/reel/\(id)/")!))
        XCTFail("Expected throttling")
      } catch {
        XCTAssertTrue(error.localizedDescription.contains("429"))
        XCTAssertTrue(error.localizedDescription.contains("retry later"))
      }
      if id == "one" { try FileManager.default.removeItem(at: tool) }
    }
  }

  func testFinderMappingOpensDirectoryBeforeCompletion() {
    let folder = URL(fileURLWithPath: "/Volumes/Media/Test", isDirectory: true)
    let task = DownloadTask(sourceURL: URL(string:"https://example.org")!, state:.ready, destinationURL:folder)
    XCTAssertEqual(task.finderDestination, folder)
  }

  func testFinderMappingRejectsWrongHostAndEscapes() throws {
    let mount = URL(fileURLWithPath: "/Volumes/Media-1", isDirectory:true)
    let origin = URL(string:"smb://192.168.1.5/Media")!
    let hint = MountedShareHint(hosts:["192.168.1.5"], share:"Media", relative:"folder/movie.mp4", directory:false)
    XCTAssertEqual(hint.resolve(mount, origin:origin)?.path, "/Volumes/Media-1/folder/movie.mp4")
    XCTAssertNil(hint.resolve(mount, origin:URL(string:"smb://192.168.1.6/Media")!))
    XCTAssertNil(MountedShareHint(hosts:["192.168.1.5"], share:"Media", relative:"../other", directory:false).resolve(mount, origin:origin))
  }

  func testInstagramReelRecognizesOnlySiteHost() {
    XCTAssertTrue(URL(string:"https://www.instagram.com/reel/a/")!.isInstagramPage)
    XCTAssertFalse(URL(string:"https://instagram.com.example.org/")!.isInstagramPage)
  }
  func testSubtitleCompletionDoesNotAdvanceMediaStreams() {
    XCTAssertNil(DownloadProgressParser.parse("progress:100%|NA|NA|/movie.en.vtt"))
    XCTAssertNil(DownloadProgressParser.parse("progress:100%|NA|NA|/movie.en.srt.part"))
    XCTAssertEqual(DownloadProgressParser.parse("progress:12%|NA|NA|/movie.f400.mp4")?.fraction, 0.12)
  }

  func testLocalTransferRateUsesTheGrowthBetweenSamples() {
    let first = LocalTransferRate.Sample(bytes: 1_000_000, timestamp: 10)
    let second = LocalTransferRate.Sample(bytes: 2_500_000, timestamp: 10.5)

    XCTAssertEqual(LocalTransferRate.bytesPerSecond(from: first, to: second), 3_000_000)
  }

  func testLocalTransferProgressUsesTheKnownInspectionSize() throws {
    let fraction = try XCTUnwrap(LocalTransferRate.fraction(transferredBytes: 1_490_000_000, expectedTotalBytes: 2_980_000_000))

    XCTAssertEqual(fraction, 0.5, accuracy: 0.0001)
    XCTAssertNil(LocalTransferRate.fraction(transferredBytes: 10, expectedTotalBytes: nil))
  }

  func testOutputMatcherIdentifiesOnlyTheTaskSpecificTemporaryFile() {
    XCTAssertTrue(DownloadOutputMatcher.matchesTemporaryFile(
      filename: "Example [luPUNB_MKXM].f571.mp4.part",
      sourceMarker: "[luPUNB_MKXM]"
    ))
    XCTAssertFalse(DownloadOutputMatcher.matchesTemporaryFile(
      filename: "Another video [other-id].f571.mp4.part",
      sourceMarker: "[luPUNB_MKXM]"
    ))
  }

  func testProgressParserReadsANSIWrappedPercentSpeedAndETA() throws {
    let progress = try XCTUnwrap(DownloadProgressParser.parse("\u{001B}[?25lprogress:  42.3%| 12.4MiB/s|00:38\u{001B}[0m"))

    XCTAssertEqual(try XCTUnwrap(progress.fraction), 0.423, accuracy: 0.0001)
    XCTAssertEqual(progress.speed, "12.4MiB/s")
    XCTAssertEqual(progress.eta, "00:38")
  }

  func testProgressParserTreatsUnknownSpeedAsUnavailable() throws {
    let progress = try XCTUnwrap(DownloadProgressParser.parse("progress:100.0%|Unknown B/s|NA"))

    XCTAssertEqual(try XCTUnwrap(progress.fraction), 1)
    XCTAssertNil(progress.speed)
    XCTAssertNil(progress.eta)
  }

  func testTwoStreamProgressCombinesVideoAndAudioIntoOneOverallFraction() {
    var composer = DownloadProgressComposer(streamCount: 2)

    XCTAssertEqual(composer.combine(.init(fraction: 0.5)).fraction, 0.25)
    XCTAssertEqual(composer.combine(.init(fraction: 1)).fraction, 0.5)
    XCTAssertEqual(composer.combine(.init(fraction: 0.4)).fraction, 0.7)
    XCTAssertEqual(composer.combine(.init(fraction: 1)).fraction, 1)
  }

  func testProgressComposerStopsDownloadProgressWhenPostProcessingStarts() {
    var composer = DownloadProgressComposer(streamCount: 2)
    _ = composer.combine(.init(fraction: 1, speed: "8 MiB/s"))

    composer.beginPostProcessing()

    XCTAssertTrue(composer.isPostProcessing)
    XCTAssertNil(composer.combine(.init(fraction: 0.1, speed: "1 MiB/s")).fraction)
  }

  func testDownloadReportsProgressPrintedByYTDlpOnStandardOutput() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceStandardOutputProgressTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    // Keep stderr open and silent while stdout exceeds pipe capacity.
    // Bound a regression with an independent watchdog.
    try "#!/bin/sh\n(sleep 4; kill -TERM $$) >/dev/null 2>&1 &\nwatchdog=$!\nsleep 0.15\ni=0; while [ $i -lt 2000 ]; do printf '%100s\\n' telemetry; i=$((i+1)); done\nkill $watchdog 2>/dev/null\nprintf 'progress: 42.3%%| 12.4MiB/s|00:38\\n'\ncase \"$*\" in *postprocess:clipray:pp:*) echo clipray:pp:Merger ;; esac\nprintf 'after_move:%s\\n' \"$CLIPRAY_OUTPUT_FILE\"\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)

    let outputURL = temporaryDirectory.appendingPathComponent("download.mp4")
    setenv("CLIPRAY_OUTPUT_FILE", outputURL.path, 1)
    defer { unsetenv("CLIPRAY_OUTPUT_FILE") }

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator)
    let task = DownloadTask(sourceURL: URL(string: "https://youtu.be/progress")!)
    let recorder = ProgressRecorder()
    _ = try await service.start(
      task: task,
      format: DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4", includesAudio: true),
      directory: temporaryDirectory,
      progress: { update in await recorder.append(update) },
      didStart: {},
      didMerge: {}
    )

    let updates = await recorder.updates()
    XCTAssertTrue(updates.contains(where: \.isMerging))
    let update = try XCTUnwrap(updates.first(where: { $0.fraction != nil }))
    XCTAssertEqual(try XCTUnwrap(update.fraction), 0.423, accuracy: 0.0001)
    XCTAssertEqual(update.speed, "12.4MiB/s")
    XCTAssertEqual(update.eta, "00:38")

    var silent = DownloadTask(sourceURL: URL(string: "https://www.instagram.com/reel/video/")!)
    silent.audioNotice = .copyright
    let single = ProgressRecorder()
    _ = try await service.start(
      task: silent,
      format: DownloadFormat(id: "v", label: "720p MP4", fileExtension: "mp4", includesAudio: false),
      directory: temporaryDirectory,
      progress: { update in await single.append(update) },
      didStart: {}, didMerge: {}
    )
    let samples = await single.updates()
    XCTAssertEqual(try XCTUnwrap(samples.compactMap(\.fraction).first), 0.423, accuracy: 0.0001)
  }

  func testInstagramBrowserOnlyOnceDuringProtectedTransferOnBothEndpoints() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let tool = folder.appendingPathComponent("yt-dlp")
    let args = folder.appendingPathComponent("arguments")
    let script = """
    #!/bin/sh
    printf '%s\\n' "$@" > "\(args.path)"
    case "$*" in
    *--cookies-from-browser*) ;;
    */private/*) echo 'ERROR: Login required' >&2; exit 1 ;;
    esac
    case "$*" in
    *--dump-single-json*) echo '{"title":"test","formats":[{"format_id":"18","ext":"mp4","height":360,"vcodec":"avc1","acodec":"aac"}]}' ;;
    *) echo 'after_move:\(folder.path)/test.mp4' ;;
    esac
    """
    try script.write(to: tool, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    try FileManager.default.copyItem(at: tool, to: folder.appendingPathComponent("ffmpeg"))
    for (isNode, browser) in [(true, NodeLoginBrowser.chrome), (true, .safari), (false, .chrome), (false, .safari)] {
      let selector: @MainActor @Sendable (URL) -> NodeLoginBrowser? = { _ in isNode ? browser : nil }
      let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(),
        executableLocator: ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [folder]),
        browserCookieSource: .init(source: browser == .safari ? .safari : .chrome),
        nodeBrowserSessions: isNode ? FixtureSession() : nil, nodeBrowser: selector)
      for clip in ["public", "private"] {
        let task = DownloadTask(sourceURL: URL(string: "https://www.instagram.com/reel/\(clip)/")!)
        func check(download: Bool) throws {
          let values = try String(contentsOf: args, encoding: .utf8).components(separatedBy: "\n")
          if clip == "public" || !download {
            XCTAssertTrue(values.contains("--ignore-config"))
            XCTAssertFalse(values.contains("--cookies-from-browser"))
            XCTAssertFalse(values.contains("--cookies"))
            return
          }
          let index = try XCTUnwrap(values.firstIndex(of: "--cookies-from-browser"))
          XCTAssertTrue(values.contains("bv*+ba/b"))
          XCTAssertEqual(values[index + 1], browser == .chrome ? "chrome" : "safari")
          XCTAssertFalse(values.contains("--cookies"))
        }
        let inspection = try await service.inspect(task: task)
        try check(download: false)
        let format = try XCTUnwrap(inspection.formats.first)
        _ = try await service.start(task: task, format: format, directory: folder)
        try check(download: true)
      }
    }
  }

  func testDownloadUsesTheSelectedLocalBrowserSessionInsteadOfAnExtensionCookie() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceBrowserTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    let argumentsURL = temporaryDirectory.appendingPathComponent("yt-dlp-arguments.txt")
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$CLIPRAY_ARGUMENTS_FILE\"\nprintf 'after_move:%s\\n' \"$CLIPRAY_OUTPUT_FILE\"\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)
    setenv("CLIPRAY_ARGUMENTS_FILE", argumentsURL.path, 1)
    setenv("CLIPRAY_OUTPUT_FILE", temporaryDirectory.appendingPathComponent("download.mp4").path, 1)
    defer { unsetenv("CLIPRAY_ARGUMENTS_FILE"); unsetenv("CLIPRAY_OUTPUT_FILE") }

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let source = BrowserCookieSourceStore(source: .chrome)
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator, browserCookieSource: source)
    _ = try await service.start(task: DownloadTask(sourceURL: URL(string: "https://x.com/example/status/1")!), format: DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4"), directory: temporaryDirectory)

    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8).split(separator: "\n").map(String.init)
    let index = try XCTUnwrap(arguments.firstIndex(of: "--cookies-from-browser"))
    XCTAssertEqual(arguments[arguments.index(after: index)], "chrome")
    for url in ["http://x.com/example/status/1", "https://x.com:8080/example/status/1"] {
      _ = try await service.start(task: DownloadTask(sourceURL: URL(string: url)!),
        format: DownloadFormat(id: "137", label: "1080p", fileExtension: "mp4"), directory: temporaryDirectory)
      XCTAssertFalse(try String(contentsOf: argumentsURL, encoding: .utf8).contains("--cookies-from-browser"))
    }
  }

  func testDownloadDoesNotReadBrowserCookiesForNonXSource() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceNonXBrowserTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    let argumentsURL = temporaryDirectory.appendingPathComponent("yt-dlp-arguments.txt")
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$CLIPRAY_ARGUMENTS_FILE\"\nprintf 'after_move:%s\\n' \"$CLIPRAY_OUTPUT_FILE\"\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)
    setenv("CLIPRAY_ARGUMENTS_FILE", argumentsURL.path, 1)
    setenv("CLIPRAY_OUTPUT_FILE", temporaryDirectory.appendingPathComponent("download.mp4").path, 1)
    defer { unsetenv("CLIPRAY_ARGUMENTS_FILE"); unsetenv("CLIPRAY_OUTPUT_FILE") }

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let source = BrowserCookieSourceStore(source: .chrome)
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator, browserCookieSource: source)
    _ = try await service.start(task: DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=public")!), format: DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4"), directory: temporaryDirectory)

    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8)
    XCTAssertFalse(arguments.contains("--cookies-from-browser"))
  }

  func testNodeBrowserSessionUsesScopedTemporaryCookieJarInsteadOfRedirectLeakingHeader() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceNodeBrowserSessionTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    let argumentsURL = temporaryDirectory.appendingPathComponent("yt-dlp-arguments.txt")
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$CLIPRAY_ARGUMENTS_FILE\"\nprintf 'after_move:%s\\n' \"$CLIPRAY_OUTPUT_FILE\"\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)
    setenv("CLIPRAY_ARGUMENTS_FILE", argumentsURL.path, 1)
    setenv("CLIPRAY_OUTPUT_FILE", temporaryDirectory.appendingPathComponent("download.mp4").path, 1)
    defer { unsetenv("CLIPRAY_ARGUMENTS_FILE"); unsetenv("CLIPRAY_OUTPUT_FILE") }

    let sessions = FixtureSession()
    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let service = DownloaderService(
      toolchainValidator: AlwaysValidToolchain(),
      executableLocator: locator,
      nodeBrowserSessions: sessions
    )

    _ = try await service.start(
      task: DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=scoped")!),
      format: DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4", includesAudio: true),
      directory: temporaryDirectory
    )

    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8).split(separator: "\n").map(String.init)
    XCTAssertFalse(arguments.contains("--add-header"))
    let cookiesIndex = try XCTUnwrap(arguments.firstIndex(of: "--cookies"))
    let cookieFile = arguments[arguments.index(after: cookiesIndex)]
    XCTAssertFalse(FileManager.default.fileExists(atPath: cookieFile))
  }

  @MainActor func testDownloadUsesChromeCookiesForYouTubeOnlyWhenExplicitlyAuthorized() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceYouTubeBrowserTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    let argumentsURL = temporaryDirectory.appendingPathComponent("yt-dlp-arguments.txt")
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$CLIPRAY_ARGUMENTS_FILE\"\nprintf 'after_move:%s\\n' \"$CLIPRAY_OUTPUT_FILE\"\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)
    setenv("CLIPRAY_ARGUMENTS_FILE", argumentsURL.path, 1)
    setenv("CLIPRAY_OUTPUT_FILE", temporaryDirectory.appendingPathComponent("download.mp4").path, 1)
    defer { unsetenv("CLIPRAY_ARGUMENTS_FILE"); unsetenv("CLIPRAY_OUTPUT_FILE") }

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let suite = "youtube-consent-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = SettingsStore(defaults: defaults)
    settings.settings.useChromeYouTubeSession = true
    let source = settings.browserPolicy
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator, browserCookieSource: source)
    _ = try await service.start(task: DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=caption")!), format: DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4"), directory: temporaryDirectory)

    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8).split(separator: "\n").map(String.init)
    let index = try XCTUnwrap(arguments.firstIndex(of: "--cookies-from-browser"))
    XCTAssertEqual(arguments[arguments.index(after: index)], "chrome")

    // No window is mounted. The same downloader must observe revocation immediately.
    settings.settings.useChromeYouTubeSession = false
    _ = try await service.start(task: DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=revoked")!), format: DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4"), directory: temporaryDirectory)
    let next = try String(contentsOf: argumentsURL, encoding: .utf8)
    XCTAssertFalse(next.contains("--cookies"))
  }

  func testDownloadUsesConfiguredLocalPOProviderForYouTube() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServicePOProviderTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    let argumentsURL = temporaryDirectory.appendingPathComponent("yt-dlp-arguments.txt")
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$CLIPRAY_ARGUMENTS_FILE\"\nprintf 'after_move:%s\\n' \"$CLIPRAY_OUTPUT_FILE\"\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)
    setenv("CLIPRAY_ARGUMENTS_FILE", argumentsURL.path, 1)
    setenv("CLIPRAY_OUTPUT_FILE", temporaryDirectory.appendingPathComponent("download.mp4").path, 1)
    defer { unsetenv("CLIPRAY_ARGUMENTS_FILE"); unsetenv("CLIPRAY_OUTPUT_FILE") }

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let provider = YouTubePOProviderConfiguration(
      pluginDirectory: URL(fileURLWithPath: "/opt/clipray/yt-dlp-plugins", isDirectory: true),
      nodeExecutable: URL(fileURLWithPath: "/opt/clipray/node", isDirectory: false),
      serverHome: URL(fileURLWithPath: "/opt/clipray/provider/server", isDirectory: true)
    )
    let service = DownloaderService(
      toolchainValidator: AlwaysValidToolchain(),
      executableLocator: locator,
      youtubePOProvider: provider
    )
    _ = try await service.start(
      task: DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=pot")!),
      format: DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4"),
      directory: temporaryDirectory
    )

    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8).split(separator: "\n").map(String.init)
    let pluginIndex = try XCTUnwrap(arguments.firstIndex(of: "--plugin-dirs"))
    XCTAssertEqual(arguments[arguments.index(after: pluginIndex)], "/opt/clipray/yt-dlp-plugins")
    let runtimeIndex = try XCTUnwrap(arguments.firstIndex(of: "--js-runtimes"))
    XCTAssertEqual(arguments[arguments.index(after: runtimeIndex)], "node:/opt/clipray/node")
    let extractorIndex = try XCTUnwrap(arguments.firstIndex(of: "--extractor-args"))
    XCTAssertEqual(arguments[arguments.index(after: extractorIndex)], "youtubepot-bgutilscript:server_home=/opt/clipray/provider/server")
  }

  func testConfiguredPOProviderLeavesPlayerChoiceToYtDlp() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServicePOProviderFallbackTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    let argumentsURL = temporaryDirectory.appendingPathComponent("yt-dlp-arguments.txt")
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$CLIPRAY_ARGUMENTS_FILE\"\nprintf 'after_move:%s\\n' \"$CLIPRAY_OUTPUT_FILE\"\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)
    setenv("CLIPRAY_ARGUMENTS_FILE", argumentsURL.path, 1)
    setenv("CLIPRAY_OUTPUT_FILE", temporaryDirectory.appendingPathComponent("download.mp4").path, 1)
    defer { unsetenv("CLIPRAY_ARGUMENTS_FILE"); unsetenv("CLIPRAY_OUTPUT_FILE") }

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let provider = YouTubePOProviderConfiguration(
      pluginDirectory: URL(fileURLWithPath: "/opt/clipray/yt-dlp-plugins", isDirectory: true),
      nodeExecutable: URL(fileURLWithPath: "/opt/clipray/node", isDirectory: false),
      serverHome: URL(fileURLWithPath: "/opt/clipray/provider/server", isDirectory: true)
    )
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator, youtubePOProvider: provider)
    _ = try await service.start(
      task: DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=provider-fallback")!),
      format: DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4"),
      directory: temporaryDirectory
    )

    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8).split(separator: "\n").map(String.init)
    let extractorIndex = try XCTUnwrap(arguments.firstIndex(of: "--extractor-args"))
    XCTAssertEqual(
      arguments[arguments.index(after: extractorIndex)],
      "youtubepot-bgutilscript:server_home=/opt/clipray/provider/server"
    )
  }

  func testDownloadUsesTheManuallySelectedAudioTrack() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    let argumentsURL = temporaryDirectory.appendingPathComponent("yt-dlp-arguments.txt")
    let outputURL = temporaryDirectory.appendingPathComponent("download.mp4")
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try """
    #!/bin/sh
    printf '%s\\n' "$@" > "$CLIPRAY_ARGUMENTS_FILE"
    printf 'after_move:%s\\n' "$CLIPRAY_OUTPUT_FILE"
    """.write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)

    let originalPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
    setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1)
    setenv("CLIPRAY_ARGUMENTS_FILE", argumentsURL.path, 1)
    setenv("CLIPRAY_OUTPUT_FILE", outputURL.path, 1)
    defer {
      setenv("PATH", originalPath, 1)
      unsetenv("CLIPRAY_ARGUMENTS_FILE")
      unsetenv("CLIPRAY_OUTPUT_FILE")
    }

    let task = DownloadTask(
      sourceURL: URL(string: "https://www.youtube.com/watch?v=audio")!,
      availableAudioTracks: [
        DownloadAudioTrack(id: "251-en", languageCode: "en", isOriginal: true),
        DownloadAudioTrack(id: "251-ja", languageCode: "ja", isOriginal: false),
      ],
      selectedAudioTrackID: "251-en"
    )
    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin:/usr/sbin:/sbin", fallbackDirectories: [toolDirectory])
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator)
    _ = try await service.start(
      task: task,
      format: DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4"),
      directory: temporaryDirectory
    )

    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8)
      .split(separator: "\n")
      .map(String.init)
    let formatIndex = try XCTUnwrap(arguments.firstIndex(of: "-f"))
    XCTAssertEqual(arguments[arguments.index(after: formatIndex)], "137+251-en")
    let ffmpegLocationIndex = try XCTUnwrap(arguments.firstIndex(of: "--ffmpeg-location"))
    XCTAssertEqual(arguments[arguments.index(after: ffmpegLocationIndex)], fakeFfmpeg.path)
    XCTAssertEqual(arguments[arguments.index(after: try XCTUnwrap(arguments.firstIndex(of: "--socket-timeout")))], "30")
    XCTAssertEqual(arguments[arguments.index(after: try XCTUnwrap(arguments.firstIndex(of: "--fragment-retries")))], "20")
    XCTAssertTrue(arguments.contains("--ignore-config"))
    XCTAssertTrue(arguments.contains("fragment:exp=1:20"))
    XCTAssertTrue(arguments.contains("http:exp=1:20"))
  }

  func testDownloadDoesNotAppendBestAudioToAnIntegratedAudioFormat() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceIntegratedAudioTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    let argumentsURL = temporaryDirectory.appendingPathComponent("yt-dlp-arguments.txt")
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$CLIPRAY_ARGUMENTS_FILE\"\nprintf 'after_move:%s\\n' \"$CLIPRAY_OUTPUT_FILE\"\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)
    setenv("CLIPRAY_ARGUMENTS_FILE", argumentsURL.path, 1)
    setenv("CLIPRAY_OUTPUT_FILE", temporaryDirectory.appendingPathComponent("download.mp4").path, 1)
    defer { unsetenv("CLIPRAY_ARGUMENTS_FILE"); unsetenv("CLIPRAY_OUTPUT_FILE") }

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator)
    _ = try await service.start(
      task: DownloadTask(sourceURL: URL(string: "https://www.pornhub.com/view_video.php?viewkey=example")!),
      format: DownloadFormat(id: "hls-474", label: "240p MP4", fileExtension: "mp4", includesAudio: true),
      directory: temporaryDirectory
    )

    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8).split(separator: "\n").map(String.init)
    let formatIndex = try XCTUnwrap(arguments.firstIndex(of: "-f"))
    XCTAssertEqual(arguments[arguments.index(after: formatIndex)], "hls-474/best[ext=mp4]/best")
  }

  func testInspectionKeepsMP4AndHighResolutionWebMVideoFormats() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceInspectionTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s' '{\"title\":\"Example\",\"formats\":[{\"format_id\":\"hls-474\",\"height\":240,\"ext\":\"mp4\",\"vcodec\":\"avc1\",\"acodec\":\"mp4a\",\"filesize_approx\":123456789},{\"format_id\":\"webm-2160\",\"height\":2160,\"ext\":\"webm\",\"vcodec\":\"vp9\",\"acodec\":\"none\"}]}'\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator)
    let inspection = try await service.inspect(task: DownloadTask(sourceURL: URL(string: "https://www.pornhub.com/view_video.php?viewkey=example")!))

    XCTAssertEqual(inspection.formats.map(\.id), ["webm-2160", "hls-474"])
    XCTAssertEqual(inspection.formats.last?.includesAudio, true)
    XCTAssertEqual(inspection.formats.last?.estimatedFileSize, 123456789)
  }

  func testInspectionOffersOneSelectableAudioTrackPerLanguageAndPrefersOriginal() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceAudioTrackInspectionTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s' '{\"title\":\"Example\",\"formats\":[{\"format_id\":\"137\",\"height\":1080,\"ext\":\"mp4\",\"vcodec\":\"avc1\",\"acodec\":\"none\"},{\"format_id\":\"251-en\",\"ext\":\"webm\",\"vcodec\":\"none\",\"acodec\":\"opus\",\"language\":\"en\",\"language_preference\":10,\"abr\":128},{\"format_id\":\"251-ja\",\"ext\":\"webm\",\"vcodec\":\"none\",\"acodec\":\"opus\",\"language\":\"ja\",\"language_preference\":-1,\"abr\":160},{\"format_id\":\"250-en\",\"ext\":\"webm\",\"vcodec\":\"none\",\"acodec\":\"opus\",\"language\":\"en\",\"language_preference\":10,\"abr\":70}]}'\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator)
    let inspection = try await service.inspect(task: DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=audio")!))

    XCTAssertEqual(inspection.audioTracks.map(\.id), ["251-en", "251-ja"])
    XCTAssertEqual(inspection.audioTracks.first?.languageCode, "en")
    XCTAssertTrue(inspection.audioTracks.first?.isOriginal == true)
  }

  func testInspectionHidesIntegratedAudioFormatsWhenMultipleAudioLanguagesExist() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceMultiAudioVideoFormatTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s' '{\"title\":\"Example\",\"formats\":[{\"format_id\":\"96-ja\",\"height\":1080,\"ext\":\"mp4\",\"vcodec\":\"avc1\",\"acodec\":\"mp4a\",\"language\":\"ja\"},{\"format_id\":\"137\",\"height\":1080,\"ext\":\"mp4\",\"vcodec\":\"avc1\",\"acodec\":\"none\"},{\"format_id\":\"251-en\",\"ext\":\"webm\",\"vcodec\":\"none\",\"acodec\":\"opus\",\"language\":\"en\",\"language_preference\":10},{\"format_id\":\"251-ja\",\"ext\":\"webm\",\"vcodec\":\"none\",\"acodec\":\"opus\",\"language\":\"ja\",\"language_preference\":-1}]}'\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator)
    let inspection = try await service.inspect(task: DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=audio")!))

    XCTAssertEqual(inspection.formats.map(\.id), ["137"])
  }

  func testYouTubeInspectionAllowsDefaultClientsFor1440pAudioAndSubtitles() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceSubtitleInspectionTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\ncase \"$*\" in *player_client=*|*--no-warnings*) exit 1;; esac\nprintf '%s' '{\"title\":\"Example\",\"formats\":[{\"format_id\":\"400\",\"height\":1440,\"ext\":\"mp4\",\"vcodec\":\"av01\",\"acodec\":\"none\"},{\"format_id\":\"140\",\"ext\":\"m4a\",\"language\":\"en\",\"vcodec\":\"none\",\"acodec\":\"mp4a\"}],\"subtitles\":{\"zh-Hans\":[{\"name\":\"Chinese (Simplified)\"}]},\"automatic_captions\":{\"en\":[{\"name\":\"English\"}]}}'\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let provider = YouTubePOProviderConfiguration(pluginDirectory: toolDirectory, nodeExecutable: toolDirectory.appendingPathComponent("node"), serverHome: toolDirectory)
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator, youtubePOProvider: provider)
    let inspection = try await service.inspect(task: DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=subtitle")!))

    XCTAssertEqual(inspection.formats.first?.id, "400")
    XCTAssertEqual(inspection.audioTracks.first?.id, "140")
    XCTAssertEqual(inspection.subtitles.first?.id, "manual:zh-Hans")
  }

  func testInspectionPrefersManualYouTubeSubtitlesAndKeepsAutomaticAlternatives() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceSubtitleInspectionTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s' '{\"title\":\"Example\",\"formats\":[{\"format_id\":\"137\",\"height\":1080,\"ext\":\"mp4\",\"vcodec\":\"avc1\"}],\"subtitles\":{\"zh-Hans\":[{\"name\":\"Chinese (Simplified)\"}]},\"automatic_captions\":{\"en\":[{\"name\":\"English\"}]}}'\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)

    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator)
    let inspection = try await service.inspect(task: DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=subtitle")!))

    XCTAssertEqual(inspection.subtitles.map(\.id), ["manual:zh-Hans", "automatic:en"])
    XCTAssertEqual(inspection.subtitles.first?.label, "Chinese (Simplified)")
  }

  func testOfflineTranslationIsRestrictedToSimplifiedChinese() {
    let en = DownloadSubtitle(id: "automatic:en-orig", languageCode: "en-orig", label: "English", isAutomatic: true)
    var task = DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=sample")!,
      availableSubtitles: [en], selectedSubtitleIDs: ["automatic:zh-Hans"])
    XCTAssertTrue(DownloaderService.canTranslate(task))
    task.selectedSubtitleIDs.append(en.id)
    XCTAssertFalse(DownloaderService.canTranslate(task))
    task.selectedSubtitleIDs = [en.id]
    XCTAssertFalse(DownloaderService.canTranslate(task))
    task.selectedSubtitleIDs = ["automatic:zh-Hans"]
    task.subtitleOutput = .externalSRT
    XCTAssertFalse(DownloaderService.canTranslate(task))
  }

  func testEmbeddedCaptionsRequireDistinctMatchingLanguagesAndNonemptyCues() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func tool(_ name: String, _ script: String) throws {
      let file = directory.appendingPathComponent(name)
      try ("#!/bin/sh\n" + script).write(to: file, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    try tool("yt-dlp", """
      while [ "$1" != "--output" ]; do shift || exit 1; done
      file="$(dirname "$2")/sample.mp4"
      touch "$file"
      echo "$file"
      """)
    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [directory])
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator)
    let chinese = DownloadSubtitle(id: "automatic:zh-Hans", languageCode: "zh-Hans", label: "Chinese", isAutomatic: true)
    let format = DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4")
    for (code, language, body, valid) in [
      ("en-orig", "zho", "这是另一条中文字幕", false), ("en-orig", "fra", "Bonjour tout le monde", false),
      ("en-orig", "eng", "这是另一条中文字幕", false), ("en-orig", "eng", "", false),
      ("en-orig", "eng", "Bonjour tout le monde, nous sommes très heureux de vous retrouver aujourd’hui pour cette nouvelle émission.", false),
      ("en-orig", "eng", "Bonjour tout le monde", false),
      ("fr", "fra", "这是另一条中文字幕", false),
      ("en-orig", "eng", "Hello world", true), ("zh-Hant", "zho", "这是简体字幕", false),
      ("zh-Hant", "zho", "這是繁體中文字幕", true), ("zh-Hant", "zho", "你好", true)
    ] {
      let other = DownloadSubtitle(id: "automatic:\(code)", languageCode: code, label: code, isAutomatic: true)
      let task = DownloadTask(sourceURL: URL(string: "https://www.youtube.com/watch?v=subtitle")!,
        availableSubtitles: [chinese, other], selectedSubtitleIDs: [chinese.id, other.id])
      try tool("ffmpeg", """
        case "$*" in
          *:0*) lang=\(language); body='\(body)' ;;
          *:1*) lang=zho; body='这是简体中文字幕' ;;
          *) exit 1 ;;
        esac
        case "$*" in
          *ffmetadata*) printf ';FFMETADATA1\\nlanguage=%s\\n' "$lang" ;;
          *) printf '1\\n00:00:00,000 --> 00:00:02,000\\n%s\\n\\n' "$body" ;;
        esac
        """)
      do {
        _ = try await service.start(task: task, format: format, directory: directory)
        XCTAssertTrue(valid, "Accepted \(language): \(body)")
      } catch DownloaderError.processFailed(_, let detail) {
        XCTAssertFalse(valid, "Rejected \(language): \(body)")
        XCTAssertTrue(detail?.contains("字幕") == true)
      }
    }
  }

  func testDownloadEmbedsTheSelectedAutomaticSubtitle() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceSubtitleDownloadTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    let argumentsURL = temporaryDirectory.appendingPathComponent("yt-dlp-arguments.txt")
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$CLIPRAY_ARGUMENTS_FILE\"\nprintf 'after_move:%s\\n' \"$CLIPRAY_OUTPUT_FILE\"\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)
    setenv("CLIPRAY_ARGUMENTS_FILE", argumentsURL.path, 1)
    setenv("CLIPRAY_OUTPUT_FILE", temporaryDirectory.appendingPathComponent("download.mp4").path, 1)
    defer { unsetenv("CLIPRAY_ARGUMENTS_FILE"); unsetenv("CLIPRAY_OUTPUT_FILE") }

    let subtitle = DownloadSubtitle(id: "automatic:en", languageCode: "en", label: "English", isAutomatic: true)
    let chineseSubtitle = DownloadSubtitle(id: "manual:zh-Hans", languageCode: "zh-Hans", label: "Chinese (Simplified)", isAutomatic: false)
    let task = DownloadTask(
      sourceURL: URL(string: "https://www.youtube.com/watch?v=subtitle")!,
      availableSubtitles: [chineseSubtitle, subtitle],
      selectedSubtitleIDs: [chineseSubtitle.id, subtitle.id]
    )
    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator)
    do {
      _ = try await service.start(task: task, format: DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4"), directory: temporaryDirectory)
      XCTFail("A zero exit status alone must not complete an embedded subtitle job")
    } catch DownloaderError.processFailed(_, let detail) {
      XCTAssertTrue(detail?.contains("字幕") == true)
    }

    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8).split(separator: "\n").map(String.init)
    XCTAssertTrue(arguments.contains("--ignore-config"))
    XCTAssertTrue(arguments.contains("--write-auto-subs"))
    XCTAssertTrue(arguments.contains("--convert-subs"))
    XCTAssertTrue(arguments.contains("--embed-subs"))
    XCTAssertTrue(arguments.contains("--write-subs"))
    XCTAssertFalse(arguments.contains("--ignore-errors"))
    XCTAssertFalse(arguments.contains("--user-agent"))
    XCTAssertTrue(arguments.contains("--abort-on-error"))
    XCTAssertEqual(arguments[arguments.index(after: try XCTUnwrap(arguments.firstIndex(of: "--sub-langs")))], "zh-Hans,en")
    XCTAssertEqual(arguments[arguments.index(after: try XCTUnwrap(arguments.firstIndex(of: "--convert-subs")))], "srt")
  }

  func testDownloadKeepsTheSelectedSubtitleExternalWhenRequested() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("DownloaderServiceExternalSubtitleTests-\(UUID().uuidString)", isDirectory: true)
    let toolDirectory = temporaryDirectory.appendingPathComponent("tools", isDirectory: true)
    let argumentsURL = temporaryDirectory.appendingPathComponent("yt-dlp-arguments.txt")
    try FileManager.default.createDirectory(at: toolDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fakeYtDlp = toolDirectory.appendingPathComponent("yt-dlp")
    try "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$CLIPRAY_ARGUMENTS_FILE\"\nprintf 'after_move:%s\\n' \"$CLIPRAY_OUTPUT_FILE\"\n".write(to: fakeYtDlp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYtDlp.path)
    let fakeFfmpeg = toolDirectory.appendingPathComponent("ffmpeg")
    try "#!/bin/sh\nexit 0\n".write(to: fakeFfmpeg, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeFfmpeg.path)
    setenv("CLIPRAY_ARGUMENTS_FILE", argumentsURL.path, 1)
    setenv("CLIPRAY_OUTPUT_FILE", temporaryDirectory.appendingPathComponent("download.mp4").path, 1)
    defer { unsetenv("CLIPRAY_ARGUMENTS_FILE"); unsetenv("CLIPRAY_OUTPUT_FILE") }

    let subtitle = DownloadSubtitle(id: "manual:zh-Hans", languageCode: "zh-Hans", label: "Chinese", isAutomatic: false)
    let task = DownloadTask(
      sourceURL: URL(string: "https://www.youtube.com/watch?v=subtitle")!,
      availableSubtitles: [subtitle],
      selectedSubtitleID: subtitle.id,
      subtitleOutput: .externalSRT
    )
    let locator = ExecutableLocator(inheritedPath: "/usr/bin:/bin", fallbackDirectories: [toolDirectory])
    let service = DownloaderService(toolchainValidator: AlwaysValidToolchain(), executableLocator: locator)
    _ = try await service.start(task: task, format: DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4"), directory: temporaryDirectory)

    let arguments = try String(contentsOf: argumentsURL, encoding: .utf8).split(separator: "\n").map(String.init)
    XCTAssertTrue(arguments.contains("--write-subs"))
    XCTAssertFalse(arguments.contains("--embed-subs"))
  }
}

private actor AlwaysValidToolchain: ToolchainValidating {
  func validate(taskID: UUID) async throws {}
  func cancel(taskID: UUID) async {}
}

private actor ProgressRecorder {
  private var values: [DownloadProgress] = []

  func append(_ value: DownloadProgress) {
    values.append(value)
  }

  func updates() -> [DownloadProgress] {
    values
  }
}

private struct FixtureSession: ScopedCookieFileProviding {
  func cookieFileContents(for url: URL) -> Data? { Data("# Netscape HTTP Cookie File\n".utf8) }
}
