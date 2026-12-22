// SPDX-License-Identifier: Apache-2.0
import Foundation

enum DownloadOutputMatcher {
  static func matchesTemporaryFile(filename: String, sourceMarker: String?) -> Bool {
    guard filename.hasSuffix(".part") else { return false }
    guard let sourceMarker, !sourceMarker.isEmpty else { return false }
    return filename.contains(sourceMarker)
  }
}

enum LocalTransferRate {
  struct Sample: Equatable, Sendable {
    let bytes: Int64
    let timestamp: TimeInterval
  }

  static func bytesPerSecond(from previous: Sample, to current: Sample) -> Int64? {
    let elapsed = current.timestamp - previous.timestamp
    let growth = current.bytes - previous.bytes
    guard elapsed > 0, growth > 0 else { return nil }
    return Int64(Double(growth) / elapsed)
  }

  static func fraction(transferredBytes: Int64, expectedTotalBytes: Int64?) -> Double? {
    guard let expectedTotalBytes, expectedTotalBytes > 0 else { return nil }
    return min(max(Double(transferredBytes) / Double(expectedTotalBytes), 0), 1)
  }
}

/// HLS downloaders do not always emit byte-rate telemetry. yt-dlp writes its
/// temporary media under the task-specific temp path, so sampling the largest
/// regular file there gives the detail view a local, real transfer rate.
actor LocalTransferMonitor {
  private let directory: URL
  private let outputDirectory: URL
  private let sourceMarker: String?
  private let expectedTotalBytes: Int64?
  private let report: @Sendable (DownloadProgress) async -> Void
  private var worker: Task<Void, Never>?
  private var destinationURL: URL?

  init(
    directory: URL,
    outputDirectory: URL,
    sourceMarker: String?,
    expectedTotalBytes: Int64?,
    report: @escaping @Sendable (DownloadProgress) async -> Void
  ) {
    self.directory = directory
    self.outputDirectory = outputDirectory
    self.sourceMarker = sourceMarker
    self.expectedTotalBytes = expectedTotalBytes
    self.report = report
  }

  func start() {
    guard worker == nil else { return }
    worker = Task { [weak self] in
      await self?.sampleUntilStopped()
    }
  }

  func stop() {
    worker?.cancel()
    worker = nil
  }

  func setDestination(path: String) {
    destinationURL = URL(fileURLWithPath: path)
  }

  private func sampleUntilStopped() async {
    var previous: LocalTransferRate.Sample?
    while !Task.isCancelled {
      if let bytes = largestFileSize(), bytes > 0 {
        let current = LocalTransferRate.Sample(bytes: bytes, timestamp: Date().timeIntervalSinceReferenceDate)
        let speed = previous.flatMap { LocalTransferRate.bytesPerSecond(from: $0, to: current) }
        await report(.init(
          fraction: LocalTransferRate.fraction(transferredBytes: bytes, expectedTotalBytes: expectedTotalBytes),
          speed: speed.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + "/s" },
          transferredBytes: bytes,
          isLocalTransferMeasurement: true
        ))
        previous = current
      }
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
  }

  private func largestFileSize() -> Int64? {
    var largest: Int64?
    if let destinationURL {
      for candidate in [destinationURL, URL(fileURLWithPath: destinationURL.path + ".part")] {
        guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize else { continue }
        largest = max(largest ?? 0, Int64(size))
      }
    }
    guard let enumerator = FileManager.default.enumerator(
      at: directory,
      includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
      options: [.skipsHiddenFiles]
    ) else { return nil }
    for case let fileURL as URL in enumerator {
      guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true,
            let size = values.fileSize else { continue }
      largest = max(largest ?? 0, Int64(size))
    }
    if let files = try? FileManager.default.contentsOfDirectory(
      at: outputDirectory,
      includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
      options: [.skipsHiddenFiles]
    ) {
      for fileURL in files where DownloadOutputMatcher.matchesTemporaryFile(
        filename: fileURL.lastPathComponent,
        sourceMarker: sourceMarker
      ) {
        guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize else { continue }
        largest = max(largest ?? 0, Int64(size))
      }
    }
    return largest
  }
}
