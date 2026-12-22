// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest
@testable import ClipRayCore

final class ToolchainValidatorTests: XCTestCase {
  func testValidatesToolsResolvedOutsideInheritedPath() async throws {
    let temporaryDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ToolchainValidatorTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
    try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    try makeExecutable(named: "yt-dlp", in: temporaryDirectory)
    try makeExecutable(named: "ffmpeg", in: temporaryDirectory)

    let locator = ExecutableLocator(
      inheritedPath: "/usr/bin:/bin:/usr/sbin:/sbin",
      fallbackDirectories: [temporaryDirectory]
    )
    let validator = ToolchainValidator(executableLocator: locator)

    try await validator.validate()
  }

  private func makeExecutable(named name: String, in directory: URL) throws {
    let executable = directory.appendingPathComponent(name)
    let expected = name == "yt-dlp" ? "--ignore-config --version" : "-version"
    try "#!/bin/sh\n[ \"$*\" = '\(expected)' ]\n".write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
  }
}
