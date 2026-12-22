// SPDX-License-Identifier: Apache-2.0
import Foundation

public struct ExecutableLocator: Sendable {
  public static let homebrewDirectories = [
    URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
    URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
  ]

  private let searchDirectories: [URL]

  public init(
    bundledToolsDirectory: URL? = Bundle.main.resourceURL?
      .appendingPathComponent("Tools", isDirectory: true),
    inheritedPath: String? = ProcessInfo.processInfo.environment["PATH"],
    fallbackDirectories: [URL] = Self.homebrewDirectories
  ) {
    let inheritedDirectories = (inheritedPath ?? "").split(separator: ":", omittingEmptySubsequences: false)
      .map { Self.directoryURL(for: String($0)) }
    var seenPaths = Set<String>()
    let bundledDirectories = bundledToolsDirectory.map { [$0] } ?? []
    searchDirectories = (bundledDirectories + inheritedDirectories + fallbackDirectories)
      .map(\.standardizedFileURL)
      .filter { seenPaths.insert($0.path).inserted }
  }

  public func executableURL(named name: String) -> URL? {
    guard !name.isEmpty, !name.contains("/") else { return nil }
    for directory in searchDirectories {
      let candidate = directory.appendingPathComponent(name).standardizedFileURL
      if FileManager.default.isExecutableFile(atPath: candidate.path) {
        return candidate
      }
    }
    return nil
  }

  private static func directoryURL(for path: String) -> URL {
    if path.isEmpty {
      return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    }
    if path.hasPrefix("/") {
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    return URL(
      fileURLWithPath: path,
      relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    )
  }
}
