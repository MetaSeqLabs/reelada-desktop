// SPDX-License-Identifier: Apache-2.0
import Foundation
import Darwin

public protocol ToolchainValidating: Sendable {
  func validate(taskID: UUID) async throws
  func cancel(taskID: UUID) async
}

public enum ToolchainValidationError: LocalizedError, Sendable, Equatable {
  case unavailable(command: String)
  case failed(command: String, status: Int32)

  public var errorDescription: String? {
    switch self {
    case let .unavailable(command):
      "Reelada could not run \(command). Install it and ensure it is on your PATH."
    case let .failed(command, status):
      "\(command) could not be validated (exit status \(status))."
    }
  }
}

public actor ToolchainValidator: ToolchainValidating {
  private let executableLocator: ExecutableLocator
  private var activeProcesses: [UUID: Process] = [:]

  public init(executableLocator: ExecutableLocator = ExecutableLocator()) {
    self.executableLocator = executableLocator
  }

  func validate() async throws {
    try await validate(taskID: UUID())
  }

  public func validate(taskID: UUID) async throws {
    try Task.checkCancellation()
    try await validate(command: "yt-dlp", taskID: taskID)
    try Task.checkCancellation()
    try await validate(command: "ffmpeg", taskID: taskID)
  }

  public func cancel(taskID: UUID) {
    guard let process = activeProcesses[taskID] else { return }
    ProcessTree.terminate(process)
  }

  private func validate(command: String, taskID: UUID) async throws {
    guard let executableURL = executableLocator.executableURL(named: command) else {
      throw ToolchainValidationError.unavailable(command: command)
    }
    let status: Int32
    do {
      status = try await withTaskCancellationHandler {
        try await run(executableURL: executableURL, command: command, taskID: taskID)
      } onCancel: {
        Task { await self.cancel(taskID: taskID) }
      }
      try Task.checkCancellation()
    } catch {
      if error is CancellationError { throw error }
      throw ToolchainValidationError.unavailable(command: command)
    }

    guard status == 0 else {
      throw ToolchainValidationError.failed(command: command, status: status)
    }
  }

  private func run(executableURL: URL, command: String, taskID: UUID) async throws -> Int32 {
    let process = Process()
    process.executableURL = executableURL
    process.arguments = command == "ffmpeg" ? ["-version"] : ["--ignore-config", "--version"]
    process.standardOutput = Pipe()
    process.standardError = Pipe()

    activeProcesses[taskID] = process
    defer { activeProcesses[taskID] = nil }

    return try await Self.runAndWait(process)
  }

  private static func runAndWait(_ process: Process) async throws -> Int32 {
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
      } catch {
        continuation.resume(throwing: error)
      }
    }
  }
}

enum ProcessTree {
  static func terminate(_ process: Process) {
    guard process.isRunning else { return }

    let rootProcessID = process.processIdentifier
    var processIDs = Set([rootProcessID])
    for _ in 0..<4 {
      for processID in processIDs {
        _ = Darwin.kill(processID, SIGSTOP)
      }

      let expandedProcessIDs = processIDs.union(descendants(of: rootProcessID))
      guard expandedProcessIDs != processIDs else { break }
      processIDs = expandedProcessIDs
    }

    for processID in processIDs where processID != rootProcessID {
      _ = Darwin.kill(processID, SIGKILL)
    }
    _ = Darwin.kill(rootProcessID, SIGKILL)
  }

  private static func descendants(of rootProcessID: Int32) -> Set<Int32> {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-axo", "pid=,ppid="]
    process.standardOutput = output
    process.standardError = Pipe()

    guard (try? process.run()) != nil else { return [] }
    process.waitUntilExit()

    let rows = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    var childrenByParent: [Int32: [Int32]] = [:]
    for row in rows.split(separator: "\n") {
      let fields = row.split(whereSeparator: \.isWhitespace)
      guard
        fields.count == 2,
        let processID = Int32(fields[0]),
        let parentProcessID = Int32(fields[1])
      else {
        continue
      }
      childrenByParent[parentProcessID, default: []].append(processID)
    }

    var result: Set<Int32> = []
    var pending = childrenByParent[rootProcessID] ?? []
    while let processID = pending.popLast() {
      guard result.insert(processID).inserted else { continue }
      pending.append(contentsOf: childrenByParent[processID] ?? [])
    }
    return result
  }
}
