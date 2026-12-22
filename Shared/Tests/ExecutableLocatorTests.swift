// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest
@testable import ClipRayCore

final class ExecutableLocatorTests: XCTestCase {
  func testFindsExecutableInFallbackDirectoryWhenInheritedPathDoesNotContainIt() throws {
    let temporaryDirectory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let fallbackDirectory = temporaryDirectory.appendingPathComponent("homebrew-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: fallbackDirectory, withIntermediateDirectories: true)
    let executable = try makeExecutable(named: "yt-dlp", in: fallbackDirectory)

    let locator = ExecutableLocator(
      inheritedPath: "/usr/bin:/bin:/usr/sbin:/sbin",
      fallbackDirectories: [fallbackDirectory]
    )

    XCTAssertEqual(locator.executableURL(named: "yt-dlp"), executable)
  }

  func testPrefersInheritedPathBeforeFallbackDirectories() throws {
    let temporaryDirectory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let pathDirectory = temporaryDirectory.appendingPathComponent("path-bin", isDirectory: true)
    let fallbackDirectory = temporaryDirectory.appendingPathComponent("homebrew-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: pathDirectory, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: fallbackDirectory, withIntermediateDirectories: true)
    let pathExecutable = try makeExecutable(named: "ffmpeg", in: pathDirectory)
    _ = try makeExecutable(named: "ffmpeg", in: fallbackDirectory)

    let locator = ExecutableLocator(
      inheritedPath: pathDirectory.path,
      fallbackDirectories: [fallbackDirectory]
    )

    XCTAssertEqual(locator.executableURL(named: "ffmpeg"), pathExecutable)
  }

  func testPrefersBundledToolsOverInheritedPath() throws {
    let temporaryDirectory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    let bundledTools = temporaryDirectory.appendingPathComponent("ClipRay.app/Contents/Resources/Tools", isDirectory: true)
    let pathDirectory = temporaryDirectory.appendingPathComponent("path-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: bundledTools, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pathDirectory, withIntermediateDirectories: true)
    let bundledExecutable = try makeExecutable(named: "yt-dlp", in: bundledTools)
    _ = try makeExecutable(named: "yt-dlp", in: pathDirectory)

    let locator = ExecutableLocator(
      bundledToolsDirectory: bundledTools,
      inheritedPath: pathDirectory.path,
      fallbackDirectories: []
    )

    XCTAssertEqual(locator.executableURL(named: "yt-dlp"), bundledExecutable)
  }

  private func makeTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ExecutableLocatorTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func makeExecutable(named name: String, in directory: URL) throws -> URL {
    let executable = directory.appendingPathComponent(name)
    try "#!/bin/sh\nexit 0\n".write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    return executable
  }
}
