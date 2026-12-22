// SPDX-License-Identifier: Apache-2.0
import Foundation

public actor TaskPersistence {
  public static let defaultFileURL: URL = {
    let appSupportDirectory = FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask
    )[0]
    return appSupportDirectory
      .appendingPathComponent("ReeladaCommunity", isDirectory: true)
      .appendingPathComponent("clipray-tasks.json")
  }()

  private let fileURL: URL

  public init(fileURL: URL = TaskPersistence.defaultFileURL) {
    // Tests may inject a temporary file, but must never write either live queue.
    let isTest = ProcessInfo.processInfo.processName == "swiftpm-testing-helper"
      || ProcessInfo.processInfo.processName == "xctest"
      || CommandLine.arguments.contains(where: { $0.hasSuffix(".xctest") })
    let root = Self.defaultFileURL.deletingLastPathComponent()
    let nodeFile = root.appendingPathComponent("Node/clipray-node-tasks.json")
    if isTest && (fileURL.path == Self.defaultFileURL.path || fileURL.path == nodeFile.path) {
      self.fileURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("ReeladaTests-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent(fileURL.lastPathComponent)
    } else {
      self.fileURL = fileURL
    }
  }

  public func load() async throws -> [DownloadTask] {
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
    let data = try Data(contentsOf: fileURL)
    return try JSONDecoder().decode([DownloadTask].self, from: data)
  }

  public func save(_ tasks: [DownloadTask]) async throws {
    let directoryURL = fileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: directoryURL,
      withIntermediateDirectories: true
    )

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(tasks)
    try data.write(to: fileURL, options: .atomic)
  }
}
