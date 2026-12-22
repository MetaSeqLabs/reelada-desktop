// SPDX-License-Identifier: GPL-3.0-only
import os
import ClipRayCore
import Foundation

enum NodeClientError: Error, Equatable {
  case invalidResponse
  case siteAuthorizationRequired(NodeSiteAuthorizationStatus)
}

extension NodeClientError: LocalizedError {
  var errorDescription: String? {
    switch self {
    case .invalidResponse:
      return "The Node returned an invalid peer response."
    case let .siteAuthorizationRequired(status):
      switch status.state {
      case .needsBrowserLogin:
        return "Sign in to YouTube in the Node's system browser before creating this task."
      case .expired:
        return "The Node's YouTube browser session has expired. Sign in again before creating this task."
      case .browserUnavailable:
        return "The Node's YouTube browser session is unavailable."
      case .unknown, .ready:
        return "The Node requires YouTube authorization before creating this task."
      }
    }
  }
}

/// Request-ID RPC client for one live direct peer transport. The transport is
/// already ticket-authorized before this client is created; no Node URL or
/// bearer credential enters this boundary.
actor NodeClient {
  nonisolated let transportKind: PeerTransportKind
  nonisolated let allowsBrowserSessionTransfer: Bool

  private let transport: any PeerTransporting
  private let defaultRequestTimeout: Duration
  private let onProgress: (@Sendable (NodeTaskSnapshot) async -> Void)?
  private let onUnexpectedClose: (@Sendable (PeerTransportCloseReason) async -> Void)?
  private var pendingResponses: [UUID: CheckedContinuation<PeerRPCResponse, Error>] = [:]
  private var receiveTask: Task<Void, Never>?
  private nonisolated let closedFlag = OSAllocatedUnfairLock(initialState: false)
  nonisolated var canPublish: Bool { closedFlag.withLock { !$0 } }
  private var isClosed = false {
    didSet { if isClosed { closedFlag.withLock { $0 = true } } }
  }
  private var taskCache: [NodeTaskSnapshot] = []

  init(
    transport: any PeerTransporting,
    defaultRequestTimeout: Duration = .seconds(15),
    allowsBrowserSessionTransfer: Bool = false,
    onProgress: (@Sendable (NodeTaskSnapshot) async -> Void)? = nil,
    onUnexpectedClose: (@Sendable (PeerTransportCloseReason) async -> Void)? = nil
  ) {
    self.onProgress = onProgress
    self.transport = transport
    self.defaultRequestTimeout = defaultRequestTimeout
    self.onUnexpectedClose = onUnexpectedClose
    transportKind = transport.kind
    self.allowsBrowserSessionTransfer = allowsBrowserSessionTransfer
  }

  func status(timeout: Duration? = nil) async throws -> NodeStatusResponse {
    guard case let .status(status) = try await send(.status, timeout: timeout) else {
      throw NodeClientError.invalidResponse
    }
    return status
  }

  /// Reads only the Node-owned, non-sensitive authorization states. Older
  /// Nodes may not implement this RPC; callers must treat that as unknown.
  func siteAuthorizations() async throws -> [NodeSiteAuthorizationStatus] {
    guard case let .siteAuthorizationStatus(statuses) = try await send(.siteAuthorizationStatus) else {
      throw NodeClientError.invalidResponse
    }
    return statuses
  }

  func tasks(timeout: Duration? = nil) async throws -> [NodeTaskSnapshot] {
    guard case let .tasks(tasks) = try await send(.tasks, timeout: timeout) else {
      throw NodeClientError.invalidResponse
    }
    return tasks
  }

  func createDestination(name: String) async throws -> NodeDestination {
    let request = try CreateNodeDestinationRequest(name: name)
    guard case let .destination(destination) = try await send(.createDestination(request)) else {
      throw NodeClientError.invalidResponse
    }
    return destination
  }

  func directoryRoots() async throws -> NodeDirectoryListing {
    guard case let .directoryListing(listing) = try await send(.directoryRoots) else {
      throw NodeClientError.invalidResponse
    }
    return listing
  }

  func directoryContents(id: UUID) async throws -> NodeDirectoryListing {
    guard case let .directoryListing(listing) = try await send(.directoryContents(id)) else {
      throw NodeClientError.invalidResponse
    }
    return listing
  }

  func createDirectory(parentID: UUID, name: String) async throws -> NodeDirectoryEntry {
    let request = try CreateNodeDirectoryRequest(parentID: parentID, name: name)
    guard case let .directoryEntry(entry) = try await send(.createDirectory(request)) else {
      throw NodeClientError.invalidResponse
    }
    return entry
  }

  func registerDestination(directoryID: UUID) async throws -> NodeDestination {
    let request = RegisterNodeDestinationRequest(directoryID: directoryID)
    guard case let .destination(destination) = try await send(.registerDestination(request)) else {
      throw NodeClientError.invalidResponse
    }
    return destination
  }

  func createTask(request: CreateNodeTaskRequest) async throws -> NodeTaskSnapshot {
    switch try await send(.createTask(request)) {
    case let .task(task):
      return task
    case let .siteAuthorizationRequired(status):
      throw NodeClientError.siteAuthorizationRequired(status)
    default:
      throw NodeClientError.invalidResponse
    }
  }

  func uploadBrowserSession(_ payload: NodeBrowserSessionPayload) async throws {
    guard case .acknowledged = try await send(.browserSessionUpload(payload)) else {
      throw NodeClientError.invalidResponse
    }
  }

  func syncBrowserSessions(_ payload: NodeBrowserSessionPayload) async throws {
    try await uploadBrowserSession(payload)
  }

  func syncBrowserSession(_ envelope: BrowserSessionEnvelope) async throws {
    guard case .acknowledged = try await send(.browserSessionEnvelopeUpload(envelope)) else {
      throw NodeClientError.invalidResponse
    }
  }

  func perform(_ action: NodeTaskAction, taskID: UUID) async throws {
    let request = NodeTaskActionRequest(action: action)
    guard case .acknowledged = try await send(.taskAction(taskID: taskID, action: request)) else {
      throw NodeClientError.invalidResponse
    }
  }

  func configure(
    taskID: UUID,
    configuration: NodeTaskConfiguration
  ) async throws -> NodeTaskSnapshot {
    guard case let .task(task) = try await send(.configureTask(taskID: taskID, configuration: configuration)) else {
      throw NodeClientError.invalidResponse
    }
    return task
  }

  func close(reason: PeerTransportCloseReason = .completed) async {
    guard !isClosed else { return }
    isClosed = true
    receiveTask?.cancel()
    receiveTask = nil
    failPending(with: PeerTransportError.notConnected)
    await transport.close(reason: reason)
  }

  private func send(_ request: PeerRPCRequest, timeout: Duration? = nil) async throws -> PeerRPCResponse {
    guard !isClosed else { throw PeerTransportError.notConnected }
    let requestID = UUID()
    var envelope = try transportKind.isRemote
      ? PeerRPCEnvelope.remoteRequest(
          request,
          allowBrowserSessionTransfer: allowsBrowserSessionTransfer,
          requestID: requestID
        )
      : PeerRPCEnvelope.request(request, requestID: requestID)
    if transportKind.isRemote, case .tasks = request {
      envelope.taskDeltaV1 = true
      envelope.progressEventsV1 = onProgress != nil
    }
    if transportKind.isRemote { envelope.acceptsCompressedTasksV1 = true }
    let data = try envelope.encodedData()
    startReceivingIfNeeded()
    let interval = timeout ?? defaultRequestTimeout
    let deadline = Task { [weak self] in
      try await Task.sleep(for: interval)
      await self?.failRequest(requestID, with: URLError(.timedOut))
    }
    defer { deadline.cancel() }

    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      var sender: Task<Void, Never>?
      defer { sender?.cancel() }
      return try await withCheckedThrowingContinuation { continuation in
        pendingResponses[requestID] = continuation
        sender = Task { [weak self, transport] in
          do {
            try Task.checkCancellation()
            try await transport.send(data)
          } catch {
            await self?.failRequest(requestID, with: error)
          }
        }
      }
    } onCancel: {
      Task { await self.failRequest(requestID, with: CancellationError()) }
    }
  }

  private func startReceivingIfNeeded() {
    guard receiveTask == nil else { return }
    let events = transport.events
    receiveTask = Task { [weak self] in
      for await event in events {
        guard let self else { return }
        await self.receive(event)
      }
      await self?.receiveLoopEnded()
    }
  }

  private func receive(_ event: PeerTransportEvent) async {
    switch event {
    case let .data(data):
      do {
        let envelope = try PeerRPCEnvelope.receive(data, transport: transportKind)
        if case .event(.authorizationRejected) = envelope.payload {
          throw PeerTransportError.unauthorized
        }
        if transportKind.isRemote, case let .event(.taskStatus(row)) = envelope.payload,
           let index = taskCache.firstIndex(where: { $0.id == row.id }),
           row.state == .downloading || row.state == .merging || row.state.isTerminal {
          taskCache[index] = row
          await onProgress?(row)
          return
        }
        guard !isClosed, case let .response(response) = envelope.payload else { return }
        let continuation = pendingResponses.removeValue(forKey: envelope.requestID)
        // Even a late snapshot advances the peer's delta baseline. Apply it in
        // channel order without reviving a cancelled or timed-out caller.
        if transportKind.isRemote, case let .tasks(rows) = response {
          if let removed = envelope.removedTaskIDs {
            let deleted = Set(removed)
            taskCache.removeAll { deleted.contains($0.id) }
            for row in rows {
              if let index = taskCache.firstIndex(where: { $0.id == row.id }) {
                taskCache[index] = row
              } else {
                taskCache.append(row)
              }
            }
          } else {
            taskCache = rows
          }
          continuation?.resume(returning: .tasks(taskCache))
        } else {
          continuation?.resume(returning: response)
        }
      } catch {
        guard !isClosed else { return }
        isClosed = true
        receiveTask = nil
        failPending(with: error)
        await transport.close(reason: .transportFailure)
        await onUnexpectedClose?(.transportFailure)
      }
    case let .closed(reason):
      guard !isClosed else { return }
      isClosed = true
      receiveTask = nil
      let error: PeerTransportError = reason == .signedOut ? .unauthorized : .directConnectionUnavailable
      failPending(with: error)
      await transport.close(reason: reason)
      await onUnexpectedClose?(reason)
    }
  }

  private func receiveLoopEnded() async {
    guard !isClosed else { return }
    isClosed = true
    receiveTask = nil
    failPending(with: PeerTransportError.directConnectionUnavailable)
    await transport.close(reason: .transportFailure)
    await onUnexpectedClose?(.transportFailure)
  }

  private func failRequest(_ requestID: UUID, with error: Error) {
    pendingResponses.removeValue(forKey: requestID)?.resume(throwing: error)
  }

  private func failPending(with error: Error) {
    let continuations = pendingResponses.values
    pendingResponses.removeAll(keepingCapacity: false)
    continuations.forEach { $0.resume(throwing: error) }
  }
}
