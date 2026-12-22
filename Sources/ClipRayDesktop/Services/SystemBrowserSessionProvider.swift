// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore
import Foundation

/// Exports task-scoped cookies from a user-selected system browser. The jar is
/// removed immediately after parsing and is never sent through the account service.
@MainActor
final class SystemBrowserSessionProvider: ObservableObject, BrowserSessionProviding {
  @Published private(set) var lastCookieCount = 0
  @Published private(set) var selectedBrowser: BrowserCookieSource
  private let executableLocator: ExecutableLocator

  init(browser: BrowserCookieSource = .chrome, executableLocator: ExecutableLocator = ExecutableLocator()) {
    selectedBrowser = browser == .none ? .chrome : browser
    self.executableLocator = executableLocator
  }

  func update(browser: BrowserCookieSource) {
    selectedBrowser = browser == .none ? .chrome : browser
  }

  func snapshot(domains: Set<String>, now: Date = .now) async throws -> BrowserSessionSnapshot {
    guard let ytDlp = executableLocator.executableURL(named: "yt-dlp") else {
      throw BrowserSessionProviderError.unavailable
    }
    let browser = selectedBrowser.rawValue
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ClipRay-BrowserBridge-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let jar = directory.appendingPathComponent("cookies.txt")
    let process = Process()
    process.executableURL = ytDlp
    // The URL is deliberately loopback: we only need yt-dlp's browser-cookie
    // loader, not a second webpage parse. This avoids hanging on a site and
    // keeps authorization independent from the task's network path.
    process.arguments = ["--ignore-config", "--cookies-from-browser", browser, "--cookies", jar.path, "--skip-download", "--ignore-errors", "--no-warnings", "--socket-timeout", "3", "--retries", "1", "https://127.0.0.1:1/"]
    // The bridge does not surface yt-dlp's page-probe diagnostics. Sending
    // them to a null sink prevents an undrained stderr pipe from filling and
    // deadlocking the child before it writes the cookie jar.
    process.standardError = FileHandle(forWritingAtPath: "/dev/null")
    _ = try await Self.run(process)
    // yt-dlp may correctly export the browser jar before the deliberate
    // loopback request fails. The jar, not the probe request status, is the
    // success criterion.
    guard let data = try? Data(contentsOf: jar), !data.isEmpty else {
      throw BrowserSessionProviderError.emptySnapshot
    }
    let cookies = try BrowserCookieJarParser.parse(data)
    let filtered = cookies.filter { cookie in
      let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
      return domains.contains { allowed in
        let normalized = allowed.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return domain == normalized || domain.hasSuffix(".\(normalized)")
      }
    }
    guard !filtered.isEmpty else { throw BrowserSessionProviderError.emptySnapshot }
    lastCookieCount = filtered.count
    return try BrowserSessionSnapshot(cookies: filtered, source: "system-browser:\(browser)", capturedAt: now)
  }

  nonisolated static func run(
    _ process: Process,
    timeoutNanoseconds: UInt64 = 10_000_000_000
  ) async throws -> Int32 {
    let completion = BrowserSessionProcessCompletion()
    return try await withCheckedThrowingContinuation { continuation in
      completion.set(continuation)
      process.terminationHandler = { process in
        completion.succeed(process.terminationStatus)
      }
      do {
        try process.run()
      } catch {
        completion.fail(error)
        return
      }
      Task {
        try? await Task.sleep(nanoseconds: timeoutNanoseconds)
        guard process.isRunning else { return }
        process.terminate()
        completion.fail(BrowserSessionProviderError.timedOut)
      }
    }
  }
}

private final class BrowserSessionProcessCompletion: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Int32, Error>?

  func set(_ continuation: CheckedContinuation<Int32, Error>) {
    lock.lock()
    self.continuation = continuation
    lock.unlock()
  }

  func succeed(_ value: Int32) {
    resume(.success(value))
  }

  func fail(_ error: Error) {
    resume(.failure(error))
  }

  private func resume(_ result: Result<Int32, Error>) {
    lock.lock()
    let continuation = self.continuation
    self.continuation = nil
    lock.unlock()
    continuation?.resume(with: result)
  }
}
