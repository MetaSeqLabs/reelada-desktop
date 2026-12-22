// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore
import Foundation
import XCTest
@testable import ClipRayDesktop

final class NodeClientTests: XCTestCase {
  func testCancellationReleasesPendingRequestBeforeRemoteDeadline() async throws {
    let transport = StubPeerTransport(kind: .webRTC, responses: [])
    let client = NodeClient(transport: transport)
    let poll = Task { try await client.tasks(timeout: .milliseconds(500)) }
    while await transport.sentEnvelopes().isEmpty { await Task.yield() }
    poll.cancel()
    do {
      _ = try await poll.value
      XCTFail("Cancelled poll returned a result")
    } catch {
      XCTAssertTrue(error is CancellationError, "Unexpected error: \(error)")
    }
    XCTAssertTrue(client.canPublish)
    await client.close()
  }

  func testSilentLANRequestsUseDefaultDeadlineWithoutReplayingMutation() async throws {
    let transport = StubPeerTransport(kind: .lan, responses: [])
    let client = NodeClient(transport: transport, defaultRequestTimeout: .milliseconds(100))
    let watchdog = Task {
      try await Task.sleep(for: .seconds(2))
      await client.close()
    }
    defer { watchdog.cancel() }
    let requests = [
      Task { _ = try await client.status(timeout: nil) },
      Task { _ = try await client.tasks(timeout: nil) },
      Task { _ = try await client.directoryRoots() },
      Task { try await client.perform(.retry, taskID: UUID()) },
    ]
    for request in requests {
      do {
        try await request.value
        XCTFail("Silent peer returned a result")
      } catch {
        XCTAssertEqual((error as? URLError)?.code, .timedOut)
      }
    }
    let sent = await transport.sentEnvelopes()
    XCTAssertEqual(sent.count, 4)
    await client.close()
  }

  func testLateSnapshotAfterCancellationStillSeedsNextDelta() async throws {
    let task = DownloadTask(sourceURL: URL(string: "https://example.com/video")!, state: .downloading)
    let snapshot = NodeTaskProjection.snapshot(from: task, progress: 0.3, shareRoot: nil)
    let transport = StubPeerTransport(kind: .webRTC, responses: [])
    let client = NodeClient(transport: transport)
    let first = Task { try await client.tasks() }
    while await transport.sentEnvelopes().isEmpty { await Task.yield() }
    first.cancel()
    do { _ = try await first.value; XCTFail("Expected cancellation") } catch is CancellationError {}
    let id = await transport.sentEnvelopes()[0].requestID
    await transport.emit(try PeerRPCEnvelope.response(.tasks([snapshot]), requestID: id).encodedData())
    let second = Task { try await client.tasks() }
    while await transport.sentEnvelopes().count < 2 { await Task.yield() }
    let next = await transport.sentEnvelopes()[1].requestID
    var delta = PeerRPCEnvelope.response(.tasks([]), requestID: next)
    delta.removedTaskIDs = []
    await transport.emit(try delta.encodedData())
    let rows = try await second.value
    XCTAssertEqual(rows.map(\.id), [task.id])
    await client.close()
  }

  func testDeltaPollKeepsUnchangedTasksAndHandlesDeletion() async throws {
    let task = DownloadTask(sourceURL: URL(string: "https://example.com/video")!, state: .downloading)
    let snapshot = NodeTaskProjection.snapshot(from: task, progress: 0.3, shareRoot: nil)
    let transport = StubPeerTransport(kind: .webRTC, responses: [.tasks([snapshot])])
    let client = NodeClient(transport: transport)
    _ = try await client.tasks()
    for i in 2...3 {
      let poll = Task { try await client.tasks() }
      while await transport.sentEnvelopes().count < i { await Task.yield() }
      let request = await transport.sentEnvelopes()[i - 1]
      let response = PeerRPCEnvelope.response(.tasks([]), requestID: request.requestID)
      var json = try XCTUnwrap(JSONSerialization.jsonObject(with: response.encodedData()) as? [String: Any])
      json["removedTaskIDs"] = i == 2 ? [] : [task.id.uuidString]
      await transport.emit(try JSONSerialization.data(withJSONObject: json))
      let result = try await poll.value
      XCTAssertEqual(result, i == 2 ? [snapshot] : [])
    }
    await client.close()
  }

  func testTasksUsesRequestIDPeerRPCAndDecodesSnapshots() async throws {
    let snapshot = NodeTaskSnapshot(
      id: UUID(),
      sourceURL: URL(string: "https://example.com/video")!,
      state: .downloading,
      title: "Video",
      selectedFormatID: "137",
      progress: 0.5,
      downloadSpeed: "2 MB/s",
      failureMessage: nil,
      outputRelativePath: nil
    )
    let transport = StubPeerTransport(kind: .lan, responses: [.tasks([snapshot])])
    let client = NodeClient(transport: transport)

    let tasks = try await client.tasks()

    XCTAssertEqual(tasks, [snapshot])
    let envelopes = await transport.sentEnvelopes()
    let envelope = try XCTUnwrap(envelopes.first)
    guard case .request(.tasks) = envelope.payload else {
      return XCTFail("Expected a task-list peer RPC request.")
    }
    XCTAssertNotEqual(envelope.requestID, UUID())
    await client.close()
  }

  func testSiteAuthorizationRequiredResponseMapsToSafeClientError() async throws {
    let status = NodeSiteAuthorizationStatus(
      site: .youTube,
      policy: .nodeBrowser,
      state: .needsBrowserLogin,
      checkedAt: nil
    )
    let transport = StubPeerTransport(kind: .lan, responses: [.siteAuthorizationRequired(status)])
    let client = NodeClient(transport: transport)
    let request = try CreateNodeTaskRequest(
      sourceURL: URL(string: "https://www.youtube.com/watch?v=test")!,
      destinationID: UUID(),
      outputMode: .mergedVideo,
      selectedFormatID: nil,
      selectedAudioTrackID: nil,
      selectedSubtitleIDs: []
    )

    do {
      _ = try await client.createTask(request: request)
      XCTFail("The structured Node authorization response must be surfaced to the controller.")
    } catch let error as NodeClientError {
      XCTAssertEqual(error, .siteAuthorizationRequired(status))
    }
    await client.close()
  }

  func testRemoteConnectionCannotUploadBrowserSession() async throws {
    let transport = StubPeerTransport(kind: .webRTC, responses: [])
    let client = NodeClient(transport: transport)
    let payload = try NodeBrowserSessionPayload(cookies: [
      .init(domain: ".youtube.com", name: "SID", value: "in-memory", path: "/", secure: true, expirationDate: nil),
    ])

    do {
      try await client.uploadBrowserSession(payload)
      XCTFail("Remote browser-session transfer must fail before sending a peer frame.")
    } catch let error as PeerProtocolError {
      XCTAssertEqual(error, .remoteCookieTransferUnavailable)
    }

    let sentEnvelopes = await transport.sentEnvelopes()
    XCTAssertTrue(sentEnvelopes.isEmpty)
    await client.close()
  }

  func testLANConnectionUploadsBrowserSessionAsPeerRPC() async throws {
    let transport = StubPeerTransport(kind: .lan, responses: [.acknowledged])
    let client = NodeClient(transport: transport)
    let payload = try NodeBrowserSessionPayload(cookies: [
      .init(domain: ".youtube.com", name: "SID", value: "in-memory", path: "/", secure: true, expirationDate: nil),
    ])

    try await client.uploadBrowserSession(payload)

    let sentEnvelopes = await transport.sentEnvelopes()
    let envelope = try XCTUnwrap(sentEnvelopes.first)
    guard case let .request(.browserSessionUpload(sentPayload)) = envelope.payload else {
      return XCTFail("Expected a browser-session peer RPC request.")
    }
    XCTAssertEqual(sentPayload, payload)
    await client.close()
  }

  func testNativeBrowserSessionEnvelopeUploadsOverWebRTC() async throws {
    let transport = StubPeerTransport(kind: .webRTC, responses: [.acknowledged])
    let client = NodeClient(transport: transport, allowsBrowserSessionTransfer: true)
    let snapshot = try BrowserSessionSnapshot(cookies: [
      .init(domain: ".youtube.com", name: "SID", value: "in-memory", path: "/", secure: true, expirationDate: nil),
    ], source: "clipray-webview")
    let envelope = try BrowserSessionEnvelope(snapshot: snapshot, ttl: 600)

    try await client.syncBrowserSession(envelope)

    let sentEnvelopes = await transport.sentEnvelopes()
    let sent = try XCTUnwrap(sentEnvelopes.first)
    guard case let .request(.browserSessionEnvelopeUpload(sentEnvelope)) = sent.payload else {
      return XCTFail("Expected a native browser-session envelope RPC request.")
    }
    XCTAssertEqual(sentEnvelope, envelope)
    await client.close()
  }

  func testClosedCandidateCannotWin() async throws {
    let path = StubPeerTransport(kind: .tcp, responses: [.tasks([])])
    let client = NodeClient(transport: path)
    _ = try await client.tasks()
    await client.close()
    XCTAssertFalse(client.canPublish)
  }

  func testInvalidPeerFrameFailsPendingRequestAndClosesTransport() async throws {
    let transport = StubPeerTransport(kind: .lan, responses: [])
    let client = NodeClient(transport: transport)
    let request = Task { try await client.tasks() }
    while await transport.sentEnvelopes().isEmpty {
      await Task.yield()
    }

    await transport.emit(Data("not-a-peer-envelope".utf8))

    do {
      _ = try await request.value
      XCTFail("An invalid peer frame must fail the pending request.")
    } catch {
      XCTAssertTrue(error is DecodingError)
    }
    await Task.yield()
    let closeReasons = await transport.closeReasons
    XCTAssertEqual(closeReasons, [.transportFailure])
  }
}

actor StubPeerTransport: PeerTransporting {
  nonisolated let kind: PeerTransportKind
  nonisolated let events: AsyncStream<PeerTransportEvent>

  private let continuation: AsyncStream<PeerTransportEvent>.Continuation
  private var responses: [PeerRPCResponse]
  private var sent: [PeerRPCEnvelope] = []
  private var connectError: Error?
  private(set) var connectedTickets: [PeerSessionTicket] = []
  private(set) var closeReasons: [PeerTransportCloseReason] = []

  init(
    kind: PeerTransportKind,
    responses: [PeerRPCResponse],
    connectError: Error? = nil
  ) {
    let stream = AsyncStream<PeerTransportEvent>.makeStream()
    self.kind = kind
    events = stream.stream
    continuation = stream.continuation
    self.responses = responses
    self.connectError = connectError
  }

  func connect(ticket: PeerSessionTicket) async throws {
    connectedTickets.append(ticket)
    if let connectError { throw connectError }
  }

  func send(_ data: Data) async throws {
    let request = try PeerRPCEnvelope.decode(data)
    sent.append(request)
    guard !responses.isEmpty else { return }
    let response = responses.removeFirst()
    continuation.yield(.data(try PeerRPCEnvelope.response(response, requestID: request.requestID).encodedData()))
  }

  func close(reason: PeerTransportCloseReason) async {
    closeReasons.append(reason)
    continuation.yield(.closed(reason))
    continuation.finish()
  }

  func sentEnvelopes() -> [PeerRPCEnvelope] { sent }

  func emit(_ data: Data) {
    continuation.yield(.data(data))
  }

  func emitClose(_ reason: PeerTransportCloseReason) {
    continuation.yield(.closed(reason))
    continuation.finish()
  }
}
