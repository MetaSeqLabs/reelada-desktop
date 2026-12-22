// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore
import XCTest
@testable import ClipRayDesktop

@MainActor
final class SystemBrowserSessionProviderTests: XCTestCase {
  func testCookieExportTimesOutAndTerminatesTheProcess() async throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", "sleep 5"]

    do {
      _ = try await SystemBrowserSessionProvider.run(process, timeoutNanoseconds: 50_000_000)
      XCTFail("A hung browser cookie export must time out.")
    } catch let error as BrowserSessionProviderError {
      XCTAssertEqual(error, .timedOut)
    }

    try? await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertFalse(process.isRunning)
  }
}
