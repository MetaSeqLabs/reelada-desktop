// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import ClipRayCore

/// The detail screen only renders transfer telemetry while media bytes are
/// actively being downloaded. Parsing and ffmpeg merging intentionally use
/// their own state labels rather than a misleading percentage.
struct TaskProgressPresentation: Equatable, Sendable {
  let fraction: Double?
  let speed: String?
  let eta: String?
  let transferredBytes: Int64?

  init?(task: DownloadTask, fraction: Double?, transferredBytes: Int64? = nil) {
    guard task.state == .downloading else { return nil }
    self.fraction = fraction.map { min(max($0, 0), 1) }
    speed = task.downloadSpeed
    eta = task.estimatedTimeRemaining
    self.transferredBytes = transferredBytes
  }

  init(fraction: Double?, speed: String?, eta: String?, transferredBytes: Int64? = nil) {
    self.fraction = fraction
    self.speed = speed
    self.eta = eta
    self.transferredBytes = transferredBytes
  }
}
