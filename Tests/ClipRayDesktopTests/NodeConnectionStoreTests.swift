// SPDX-License-Identifier: GPL-3.0-only
@testable import ClipRayCore
import Foundation
import XCTest
@testable import ClipRayDesktop

@MainActor
final class NodeConnectionStoreTests: XCTestCase {
  private func configurationStore(_ row: NodeTaskSnapshot, replies: [PeerRPCResponse]) async throws
    -> (NodeConnectionStore, StubPeerTransport) {
    let status = NodeStatusResponse(descriptor: NodeDescriptor(id: UUID(), name: "mini", version: "1.1"))
    let lan = StubPeerTransport(kind: .lan, responses: [.status(status), .tasks([row])] + replies)
    let store = NodeConnectionStore(accountSession: StubDesktopAccountPeerSession(),
      transportFactory: RecordingNodePeerTransportFactory(lan: lan, webRTC: StubPeerTransport(kind: .webRTC, responses: [])))
    try await store.connect(to: .fixture(id: "mini"))
    store.stopPolling()
    return (store, lan)
  }

  private let ready = NodeTaskSnapshot(id: UUID(), sourceURL: nil, state: .ready, title: "clip",
    selectedFormatID: "720", progress: nil, downloadSpeed: nil, failureMessage: nil, outputRelativePath: nil)

  func testStartAfterConfigurationChangesSendsLatestSettingsFirst() async throws {
    let desired = NodeTaskConfiguration(selectedFormatID: "1080", selectedAudioTrackID: "en", selectedSubtitleIDs: ["zh"])
    let (store, lan) = try await configurationStore(ready, replies: [.task(ready.applying(desired)), .acknowledged])
    defer { store.disconnect() }
    store.mutateConfiguration(taskID: ready.id) { $0.selectedFormatID = "1080" }
    store.mutateConfiguration(taskID: ready.id) { $0.selectedAudioTrackID = "en" }
    store.mutateConfiguration(taskID: ready.id) { $0.selectedSubtitleIDs = ["zh"] }
    try await store.perform(.start, taskID: ready.id)
    let requests = await lan.sentEnvelopes()
    XCTAssertEqual(requests.dropFirst(2).map(\.payload), [
      .request(.configureTask(taskID: ready.id, configuration: desired)),
      .request(.taskAction(taskID: ready.id, action: NodeTaskActionRequest(action: .start)))
    ])
  }

  func testStartAfterConfigurationDisconnectDoesNotSendOrRestoreError() async throws {
    let (store, lan) = try await configurationStore(ready, replies: [])
    store.mutateConfiguration(taskID: ready.id) { $0.selectedFormatID = "1080" }
    Task { @MainActor in store.disconnect() }
    do {
      try await store.perform(.start, taskID: ready.id)
      XCTFail("Disconnected task was started")
    } catch is CancellationError {}
    XCTAssertNil(store.lastError)
    let requests = await lan.sentEnvelopes()
    XCTAssertFalse(requests.contains {
      if case .request(.taskAction) = $0.payload { return true }
      return false
    })
  }

  func testStartAfterConfigurationFailureAllowsRetryOfCancelledTask() async throws {
    let cancelled = NodeTaskSnapshot(id: ready.id, sourceURL: nil, state: .cancelled, title: "clip",
      selectedFormatID: "720", progress: nil, downloadSpeed: nil, failureMessage: nil, outputRelativePath: nil)
    let status = NodeStatusResponse(descriptor: NodeDescriptor(id: UUID(), name: "mini", version: "1.1"))
    let (store, lan) = try await configurationStore(ready, replies: [
      .acknowledged, .status(status), .tasks([cancelled]), .acknowledged
    ])
    defer { store.disconnect() }
    store.mutateConfiguration(taskID: ready.id) { $0.selectedFormatID = "1080" }
    await store.waitForConfigurationUpdates()
    await store.refresh()
    XCTAssertEqual(store.tasks.first?.state, .cancelled)
    try await store.perform(.retry, taskID: ready.id)
    let requests = await lan.sentEnvelopes()
    XCTAssertEqual(requests.last?.payload, .request(.taskAction(taskID: ready.id, action: .init(action: .retry))))
  }

  func testStartAfterConfigurationRejectionRestoresConfirmedSelectionAndStops() async throws {
    for reply in [PeerRPCResponse.acknowledged, .task(ready)] {
      let (store, lan) = try await configurationStore(ready, replies: [reply, .acknowledged, .acknowledged])
      defer { store.disconnect() }
      store.mutateConfiguration(taskID: ready.id) { $0.selectedFormatID = "1080" }
      await store.waitForConfigurationUpdates()
      XCTAssertEqual(store.tasks.first?.selectedFormatID, "720")
      for action in [NodeTaskAction.start, .retry] {
        do {
          try await store.perform(action, taskID: ready.id)
          XCTFail("Unconfirmed settings must prevent \(action)")
        } catch NodeConnectionStoreError.configurationNotConfirmed { XCTAssertNotNil(store.lastError) }
      }
      let requests = await lan.sentEnvelopes()
      XCTAssertEqual(requests.count, 3)
    }
  }

  func testNodeLocationVisibility() async throws {
    let suite = UUID().uuidString
    let other = UUID().uuidString
    defer {
      for name in [suite, other] { UserDefaults.standard.removePersistentDomain(forName: name) }
    }
    let first = UUID(), second = UUID()
    let status = NodeStatusResponse(
      descriptor: NodeDescriptor(id: UUID(), name: "mini", version: "1.1"),
      defaultDestinationID: first,
      destinations: [NodeDestination(id: first, name: "Downloads"), NodeDestination(id: second, name: "Videos")])
    func connect(_ name: String, _ node: String) async throws -> (NodeConnectionStore, StubPeerTransport) {
      let lan = StubPeerTransport(kind: .lan, responses: [.status(status), .tasks([])])
      let store = NodeConnectionStore(
        accountSession: StubDesktopAccountPeerSession(),
        transportFactory: RecordingNodePeerTransportFactory(lan: lan, webRTC: StubPeerTransport(kind: .webRTC, responses: [])),
        locationDefaults: UserDefaults(suiteName: name)!)
      try await store.connect(to: .fixture(id: node))
      store.stopPolling()
      return (store, lan)
    }
    let (store, lan) = try await connect(suite, "A")
    let before = await lan.sentEnvelopes().count
    store.setDestinationHidden(true, id: first)
    XCTAssertEqual(store.visibleDestinations.map(\.id), [second])
    XCTAssertTrue(store.isSelectedDestination(second))
    XCTAssertEqual(store.destinations.count, 2)
    let after = await lan.sentEnvelopes().count
    XCTAssertEqual(before, after)
    store.disconnect()
    let (restored, _) = try await connect(suite, "A")
    XCTAssertEqual(restored.visibleDestinations.map(\.id), [second])
    XCTAssertTrue(restored.isSelectedDestination(second))
    let (differentNode, _) = try await connect(suite, "B")
    let (differentController, _) = try await connect(other, "A")
    XCTAssertEqual(differentNode.visibleDestinations.count, 2)
    XCTAssertEqual(differentController.visibleDestinations.count, 2)
    restored.setDestinationHidden(true, id: second)
    XCTAssertTrue(restored.visibleDestinations.isEmpty)
    do {
      try await restored.enqueue(URL(string: "https://example.org/video")!)
      XCTFail("Hidden default was used")
    } catch NodeConnectionStoreError.missingDefaultDestination {}
    restored.setDestinationHidden(false, id: second)
    restored.setDestinationHidden(false, id: first)
    XCTAssertEqual(restored.visibleDestinations.map(\.id), [first, second])
  }

  func testStalledPublicPollRecoversCompletionWithoutReplayingActions() async throws {
    let status = NodeStatusResponse(descriptor: NodeDescriptor(id: UUID(), name: "mini", version: "1.1"))
    let id = UUID()
    func row(_ state: DownloadTaskState) -> NodeTaskSnapshot {
      NodeTaskSnapshot(id: id, sourceURL: nil, state: state, title: "clip",
        selectedFormatID: nil, progress: state == .completed ? 1 : 0.14,
        downloadSpeed: nil, failureMessage: nil, outputRelativePath: nil)
    }
    let failure = PeerTransportError.directConnectionUnavailable
    let stalled = StubPeerTransport(kind: .tcp, responses: [.status(status), .tasks([row(.downloading)])])
    let good = StubPeerTransport(kind: .tcp, responses: [.status(status), .tasks([row(.completed)])])
    let factory = QueuedNodePeerTransportFactory(lan: [
      StubPeerTransport(kind: .lan, responses: [], connectError: failure)
    ], webRTC: (0..<2).map { _ in StubPeerTransport(kind: .webRTC, responses: [], connectError: failure) })
    factory.backups = [stalled, good]
    let store = NodeConnectionStore(accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(), transportFactory: factory, initialSyncTimeout: .milliseconds(200))
    try await store.connect(to: .fixture(id: "mini"))
    defer { store.disconnect() }
    XCTAssertEqual(store.tasks.first?.progress, 0.14)
    let watchdog = Task {
      try await Task.sleep(for: .seconds(2))
      await stalled.emitClose(.transportFailure)
    }
    defer { watchdog.cancel() }
    await store.refresh()
    XCTAssertEqual(store.tasks.first?.state, .completed)
    let requests = await good.sentEnvelopes()
    XCTAssertEqual(requests.map(\.payload), [.request(.status), .request(.tasks)])
  }

  func testTCPPortConflictDoesNotCancelPendingWebRTC() async throws {
    let web = StubPeerTransport(kind: .webRTC, responses: [])
    let factory = QueuedNodePeerTransportFactory(lan: [
      StubPeerTransport(kind: .lan, responses: [], connectError: PeerTransportError.directConnectionUnavailable)
    ], webRTC: [web])
    let last = StubPeerTransport(kind: .tcp, responses: [], connectError: POSIXError(.EADDRINUSE))
    factory.backups = (0..<2).map { _ in
      StubPeerTransport(kind: .tcp, responses: [], connectError: POSIXError(.EADDRINUSE))
    } + [last]
    let store = NodeConnectionStore(accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(), transportFactory: factory, initialSyncTimeout: .seconds(12))
    let responder = Task {
      while await last.closeReasons.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
      let status = NodeStatusResponse(descriptor: NodeDescriptor(id: UUID(), name: "mini", version: "1.1"))
      for (index, reply) in [PeerRPCResponse.status(status), .tasks([])].enumerated() {
        while await web.sentEnvelopes().count <= index { try await Task.sleep(for: .milliseconds(20)) }
        let id = await web.sentEnvelopes()[index].requestID
        try await web.emit(PeerRPCEnvelope.response(reply, requestID: id).encodedData())
      }
    }
    defer { responder.cancel(); store.disconnect() }
    try await store.connect(to: .fixture(id: "mini"))
    try await responder.value
    XCTAssertEqual(store.connectionKind, .webRTC)
  }

  func testTCPPortConflictDoesNotMaskTicketTimeout() async throws {
    let failure = PeerTransportError.directConnectionUnavailable
    let factory = QueuedNodePeerTransportFactory(lan: [
      StubPeerTransport(kind: .lan, responses: [], connectError: failure)
    ], webRTC: [StubPeerTransport(kind: .webRTC, responses: [], connectError: failure)])
    factory.tcp = StubPeerTransport(kind: .tcp, responses: [], connectError: POSIXError(.EADDRINUSE))
    let session = StubDesktopAccountPeerSession()
    session.timeoutOnRequest = 3
    let store = NodeConnectionStore(accountSession: session, discovery: NodeDiscoveryService(), transportFactory: factory)
    defer { store.disconnect() }
    do {
      try await store.connect(to: .fixture(id: "mini"))
      XCTFail("published without a ticket")
    } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
    XCTAssertEqual(session.createdPeerSessionNodeIDs.count, 3)
  }

  func testTCPPortConflictRecoveryAndExhaustion() async throws {
    for persistent in [false, true] {
      let failure = PeerTransportError.directConnectionUnavailable
      let factory = QueuedNodePeerTransportFactory(lan: [
        StubPeerTransport(kind: .lan, responses: [], connectError: failure)
      ], webRTC: [StubPeerTransport(kind: .webRTC, responses: [], connectError: failure)])
      let status = NodeStatusResponse(descriptor: NodeDescriptor(id: UUID(), name: "mini", version: "1.1"))
      for _ in 0..<(persistent ? 3 : 1) {
        factory.backups.append(StubPeerTransport(kind: .tcp, responses: [], connectError: POSIXError(.EADDRINUSE)))
      }
      factory.backups.append(StubPeerTransport(kind: .tcp, responses: [.status(status), .tasks([])]))
      let session = StubDesktopAccountPeerSession()
      let store = NodeConnectionStore(accountSession: session, discovery: NodeDiscoveryService(), transportFactory: factory)
      defer { store.disconnect() }
      do {
        try await store.connect(to: .fixture(id: "mini"))
        XCTAssertFalse(persistent)
        XCTAssertEqual(store.connectionKind, .tcp)
      } catch {
        XCTAssertTrue(persistent)
        XCTAssertEqual((error as? POSIXError)?.code, .EADDRINUSE)
        XCTAssertTrue(localizedNodeErrorMessage(store.lastError, using: AppStrings(language: .simplifiedChinese)).contains("54187"))
      }
      XCTAssertEqual(session.createdPeerSessionNodeIDs.count, persistent ? 4 : 3)
    }
  }

  func testTCPRecoversLostDialAndStalledTaskListWithNewInvitations() async throws {
    let status = NodeStatusResponse(descriptor: NodeDescriptor(id: UUID(), name: "mini", version: "1.1"))
    let failure = PeerTransportError.directConnectionUnavailable
    let factory = QueuedNodePeerTransportFactory(lan: [
      StubPeerTransport(kind: .lan, responses: [], connectError: failure)
    ], webRTC: [StubPeerTransport(kind: .webRTC, responses: [], connectError: failure)])
    factory.backups = [
      StubPeerTransport(kind: .tcp, responses: [], connectError: failure),
      StubPeerTransport(kind: .tcp, responses: [.status(status)]),
      StubPeerTransport(kind: .tcp, responses: [.status(status), .tasks([])])
    ]
    let session = StubDesktopAccountPeerSession()
    let store = NodeConnectionStore(accountSession: session, discovery: NodeDiscoveryService(),
      transportFactory: factory, initialSyncTimeout: .milliseconds(150))
    defer { store.disconnect() }
    try await store.connect(to: .fixture(id: "mini"))
    XCTAssertEqual(store.connectionKind, .tcp)
    XCTAssertEqual(session.createdPeerSessionNodeIDs.count, 4)
    XCTAssertEqual(store.selectedNode?.id, status.descriptor.id)
  }

  func testTCPBackupPublishesActualKindAndCreatesOnce() async throws {
    let id = UUID()
    let url = URL(string: "https://example.com/clip")!
    let row = NodeTaskSnapshot(id: UUID(), sourceURL: url, state: .inspecting, title: "clip",
      selectedFormatID: nil, progress: nil, downloadSpeed: nil, failureMessage: nil,
      outputRelativePath: nil, destinationID: id)
    let tcp = StubPeerTransport(kind: .tcp, responses: [
      .status(.init(descriptor: .init(id: id, name: "mini", version: "1.1.0"),
                    defaultDestinationID: id, destinations: [.init(id: id, name: "Downloads")])),
      .tasks([]), .task(row)])
    let fail = PeerTransportError.directConnectionUnavailable
    let factory = QueuedNodePeerTransportFactory(lan: [StubPeerTransport(kind: .lan, responses: [], connectError: fail)],
      webRTC: [StubPeerTransport(kind: .webRTC, responses: [], connectError: fail)])
    factory.tcp = tcp
    let store = NodeConnectionStore(accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(), transportFactory: factory, pollInterval: .seconds(60))
    defer { store.disconnect() }
    try await store.connect(to: .fixture(id: "mini"))
    XCTAssertEqual(store.connectionKind, .tcp)
    try await store.enqueue(url)
    let requests = await tcp.sentEnvelopes()
    XCTAssertEqual(requests.filter { if case .request(.createTask) = $0.payload { true } else { false } }.count, 1)
    XCTAssertTrue(requests.contains { $0.progressEventsV1 == true })
  }

  func testWireRejectionStopsBackup() async throws {
    let session = StubDesktopAccountPeerSession()
    let path = StubPeerTransport(kind: .webRTC, responses: [])
    let factory = QueuedNodePeerTransportFactory(lan: [
      StubPeerTransport(kind: .lan, responses: [], connectError: PeerTransportError.directConnectionUnavailable)],
      webRTC: [path])
    let store = NodeConnectionStore(accountSession: session, discovery: NodeDiscoveryService(), transportFactory: factory)
    await path.emit(Data(#"{"protocolVersion":1,"requestID":"00000000-0000-0000-0000-000000000000","payload":{"type":"event","payload":{"type":"authorizationRejected"}}}"#.utf8))
    do { try await store.connect(to: .fixture(id:"mini")); XCTFail() }
    catch { XCTAssertEqual(error as? PeerTransportError, .unauthorized) }
    XCTAssertEqual(session.createdPeerSessionNodeIDs.count, 1)
  }

  func testNoBackupAfterAuthenticationFailure() async throws {
    let account = StubDesktopAccountPeerSession()
    let factory = QueuedNodePeerTransportFactory(lan: [
      StubPeerTransport(kind: .lan, responses: [], connectError: PeerTransportError.directConnectionUnavailable)],
      webRTC: [StubPeerTransport(kind: .webRTC, responses: [], connectError: PeerTransportError.unauthorized)])
    let store = NodeConnectionStore(accountSession: account, discovery: NodeDiscoveryService(), transportFactory: factory)
    do { try await store.connect(to: .fixture(id: "mini")); XCTFail() }
    catch { XCTAssertEqual(error as? PeerTransportError, .unauthorized) }
    XCTAssertEqual(account.createdPeerSessionNodeIDs.count, 1)
  }
  func testSameAccountConnectionKeepsTicketAndAddressOnlyForLivePeerSession() async throws {
    let descriptor = NodeDescriptor(id: UUID(), name: "Studio Node", version: "1.0")
    let lan = StubPeerTransport(
      kind: .lan,
      responses: [.status(NodeStatusResponse(descriptor: descriptor)), .tasks([])]
    )
    let webRTC = StubPeerTransport(kind: .webRTC, responses: [])
    let account = StubDesktopAccountPeerSession()
    let transports = RecordingNodePeerTransportFactory(lan: lan, webRTC: webRTC)
    let store = NodeConnectionStore(
      accountSession: account,
      discovery: NodeDiscoveryService(),
      transportFactory: transports,
      pollInterval: .seconds(60)
    )
    let node = AccountNodeInstallation.fixture(id: "node-server-id")
    store.record(error: NodeConnectionStoreError.directConnectionUnavailable)
    try await store.connect(to: node)
    XCTAssertNil(store.lastError)
    XCTAssertNil(store.lastErrorMessage)

    XCTAssertEqual(account.createdPeerSessionNodeIDs, ["node-server-id"])
    let connectedTickets = await lan.connectedTickets
    XCTAssertEqual(connectedTickets, [PeerSessionTicket(serialized: "signed-peer-ticket")])
    XCTAssertEqual(transports.creationOrder, [.lan])
    XCTAssertEqual(store.connectionKind, .lan)
    XCTAssertEqual(store.selectedNode, descriptor)
    XCTAssertNil(store.endpoint)

    store.disconnect()
    await Task.yield()

    XCTAssertFalse(store.isRemoteMode)
    XCTAssertNil(store.endpoint)
    XCTAssertNil(store.connectionKind)
    XCTAssertNil(store.selectedNode)
  }

  func testAccountSignOutClosesTheLivePeerSession() async throws {
    let descriptor = NodeDescriptor(id: UUID(), name: "Studio Node", version: "1.0")
    let lan = StubPeerTransport(
      kind: .lan,
      responses: [.status(NodeStatusResponse(descriptor: descriptor)), .tasks([])]
    )
    let store = NodeConnectionStore(
      accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(
        lan: lan,
        webRTC: StubPeerTransport(kind: .webRTC, responses: [])
      ),
      pollInterval: .seconds(60)
    )
    try await store.connect(to: .fixture(id: "node-server-id"))

    await store.accountDidSignOut()

    XCTAssertFalse(store.isRemoteMode)
    XCTAssertEqual(store.connectionState, .local)
    let closeReasons = await lan.closeReasons
    XCTAssertEqual(closeReasons, [.signedOut])
  }

  func testThumbnailFrameFromLocalMovieOnly() async throws {
    let reader = PreviewFrames()
    let network = await reader.jpeg(for: URL(string: "https://example.com/clip.mp4")!)
    XCTAssertNil(network)
    guard let tool = ExecutableLocator(inheritedPath: nil).executableURL(named: "ffmpeg") else {
      throw XCTSkip("FFmpeg not installed")
    }
    let movie = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    defer { try? FileManager.default.removeItem(at: movie) }
    let maker = Process()
    maker.executableURL = tool
    maker.arguments = ["-v","error","-f","lavfi","-i","color=red:size=128x96","-frames:v","1","-c:v","mpeg4",movie.path]
    try maker.run()
    maker.waitUntilExit()
    XCTAssertEqual(maker.terminationStatus, 0)
    let jpeg = await reader.jpeg(for: movie)
    XCTAssertEqual(jpeg?.prefix(3), Data([0xff,0xd8,0xff]))
  }

  func testThumbnailFallbackKeepsShareHintOutOfLocalTaskStorage() throws {
    let task = DownloadTask(sourceURL: URL(string: "https://x.com/test")!, state: .completed)
    var row = NodeTaskProjection.snapshot(from: task, shareRoot: nil)
    let hint = MountedShareHint(hosts: ["mini"], share: "Downloads", relative: "movie.mp4", directory: false)
    row.mountedShare = hint
    let display = row.applying(row.configuration).displayTask
    XCTAssertEqual(display.previewShare, hint)
    XCTAssertNil(display.targetPath)
    XCTAssertNil(try JSONDecoder().decode(DownloadTask.self, from: JSONEncoder().encode(display)).previewShare)
  }

  func testRemoteSiteThumbnailSurvivesSyncAndConfiguration() throws {
    for (site, image) in [
      ("instagram.com", "https://scontent-lax3-2.cdninstagram.com/v/image.jpg?oe=123&oh=abc"),
      ("x.com", "https://pbs.twimg.com/media/video.jpg?format=jpg&name=small"),
      ("cn.pornhub.com", "https://ei.phncdn.com/videos/frame.jpg")
    ] {
      let task = DownloadTask(sourceURL: URL(string: "https://" + site)!,
                              state: .completed, thumbnailURL: URL(string: image))
      let row = NodeTaskProjection.snapshot(from: task, shareRoot: nil)
      let data = try JSONEncoder().encode(row)
      let decoded = try JSONDecoder().decode(NodeTaskSnapshot.self, from: data)
      XCTAssertEqual(decoded.applying(decoded.configuration).displayTask.thumbnailURL, task.thumbnailURL)
      for unsafe in ["file:///tmp/a", "https://127.0.0.1/a", "https://evilcdninstagram.com/a",
                     "https://user:pwd@pbs.twimg.com/a", "http://pbs.twimg.com/a",
                     "https://pbs.twimg.com:8443/a", "https://pbs.twimg.com/a?token=secret"] {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["thumbnailURL"] = unsafe
        let invalid = try JSONDecoder().decode(NodeTaskSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(invalid.displayTask.thumbnailURL)
      }
    }
  }

  func testRemoteYouTubeThumbnailSurvivesProjectionAndConfiguration() throws {
    for link in ["www.youtube.com/watch?v=Example_001&list=abc", "youtu.be/Example_001",
                 "m.youtube.com/shorts/Example_001", "www.youtube.com/embed/Example_001"] {
      let task = DownloadTask(sourceURL: try XCTUnwrap(URL(string: "https://" + link)), state: .completed)
      let row = NodeTaskProjection.snapshot(from: task, shareRoot: nil)
      let decoded = try JSONDecoder().decode(NodeTaskSnapshot.self, from: JSONEncoder().encode(row))
      XCTAssertEqual(decoded.applying(decoded.configuration).displayTask.thumbnailURL?.absoluteString,
                     "https://i.ytimg.com/vi/Example_001/maxresdefault.jpg")
    }
    for link in ["notyoutube.com/watch?v=Example_001", "youtube.com/watch?v=bad%2Fpath", "youtube.com/playlist?list=abc"] {
      let task = DownloadTask(sourceURL: try XCTUnwrap(URL(string: "https://" + link)))
      XCTAssertNil(NodeTaskProjection.snapshot(from: task, shareRoot: nil).displayTask.thumbnailURL)
    }
  }

  func testProgressEventUpdatesWithoutAnotherPoll() async throws {
    let status = NodeStatusResponse(descriptor: .init(id: UUID(), name: "Remote", version: "1"))
    let task = DownloadTask(sourceURL: URL(string: "https://example.com")!, state: .downloading)
    let web = StubPeerTransport(kind: .webRTC, responses: [
      .status(status), .tasks([NodeTaskProjection.snapshot(from: task, progress: 0, shareRoot: nil)])
    ])
    let lan = StubPeerTransport(kind: .lan, responses: [], connectError: PeerTransportError.directConnectionUnavailable)
    let store = NodeConnectionStore(accountSession: StubDesktopAccountPeerSession(), discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(lan: lan, webRTC: web))
    try await store.connect(to: .fixture(id: "remote-node"))
    let snapshot = NodeTaskProjection.snapshot(from: task, progress: 0.12, shareRoot: nil)
    await web.emit(try PeerRPCEnvelope.event(.taskStatus(snapshot)).encodedData())
    for _ in 0..<50 where store.tasks.first?.progress != 0.12 {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(store.tasks.first?.progress, 0.12)
    store.disconnect()
  }

  func testRemotePollPrioritizesTasksOverRepeatedStatus() async throws {
    let status = NodeStatusResponse(descriptor: .init(id: UUID(), name: "Remote", version: "1"))
    let task = DownloadTask(sourceURL: URL(string: "https://example.com")!, state: .downloading)
    let web = StubPeerTransport(kind: .webRTC, responses: [
      .status(status), .tasks([]), .tasks([NodeTaskProjection.snapshot(from: task, progress: 0.6, shareRoot: nil)])
    ])
    let lan = StubPeerTransport(kind: .lan, responses: [], connectError: PeerTransportError.directConnectionUnavailable)
    let store = NodeConnectionStore(accountSession: StubDesktopAccountPeerSession(), discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(lan: lan, webRTC: web))
    try await store.connect(to: .fixture(id: "remote-node"))
    await store.refresh()
    XCTAssertEqual(store.tasks.first?.progress, 0.6)
    store.disconnect()
  }

  func testConnectionFallsBackFromUnavailableBonjourToDirectWebRTC() async throws {
    let descriptor = NodeDescriptor(id: UUID(), name: "Remote Node", version: "1.0")
    let lan = StubPeerTransport(
      kind: .lan,
      responses: [],
      connectError: PeerTransportError.directConnectionUnavailable
    )
    let webRTC = StubPeerTransport(
      kind: .webRTC,
      responses: [.status(NodeStatusResponse(descriptor: descriptor)), .tasks([])]
    )
    let transports = RecordingNodePeerTransportFactory(lan: lan, webRTC: webRTC)
    let store = NodeConnectionStore(
      accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(),
      transportFactory: transports,
      pollInterval: .seconds(60)
    )

    try await store.connect(to: .fixture(id: "remote-node"))

    XCTAssertEqual(transports.creationOrder, [.lan, .webRTC])
    XCTAssertEqual(store.connectionKind, .webRTC)
    let lanCloseReasons = await lan.closeReasons
    XCTAssertEqual(lanCloseReasons, [.transportFailure])
  }

  func testPublicTimeoutRenegotiatesWithFreshTicketBeforeFetchingTasks() async throws {
    try await assertPublicRecovery(after: URLError(.timedOut))
  }

  func testPublicNodeClosingHandshakeBeforeLocalDeadlineAlsoRecovers() async throws {
    try await assertPublicRecovery(after: PeerTransportError.directConnectionUnavailable)
  }

  private func assertPublicRecovery(after error: Error) async throws {
    let session = StubDesktopAccountPeerSession()
    let stalled = StubPeerTransport(kind: .webRTC, responses: [], connectError: error)
    let descriptor = NodeDescriptor(id: UUID(), name: "Remote", version: "1.1")
    let recovered = StubPeerTransport(kind: .webRTC, responses: [
      .status(NodeStatusResponse(descriptor: descriptor)), .tasks([])
    ])
    let factory = QueuedNodePeerTransportFactory(lan: [
      StubPeerTransport(kind: .lan, responses: [], connectError: PeerTransportError.directConnectionUnavailable)
    ], webRTC: [stalled, recovered])
    let store = NodeConnectionStore(accountSession: session, discovery: NodeDiscoveryService(),
                                    transportFactory: factory, pollInterval: .seconds(60))
    try await store.connect(to: .fixture(id: "mini"))
    defer { store.disconnect() }
    XCTAssertEqual(store.connectionKind, .webRTC)
    XCTAssertEqual(session.createdPeerSessionNodeIDs, ["mini", "mini"])
    let first = await stalled.connectedTickets
    let second = await recovered.connectedTickets
    let closed = await stalled.closeReasons
    XCTAssertEqual(closed, [.transportFailure])
    XCTAssertEqual(first.count, 1)
    XCTAssertEqual(second.count, 1)
    XCTAssertNotEqual(first, second)
  }

  func testPublicInitialSyncTimeoutReopensBeforePublishingNode() async throws {
    let stalled = StubPeerTransport(kind: .webRTC, responses: [])
    let descriptor = NodeDescriptor(id: UUID(), name: "Remote", version: "1.1")
    let good = StubPeerTransport(kind: .webRTC, responses: [
      .status(NodeStatusResponse(descriptor: descriptor)), .tasks([])
    ])
    let factory = QueuedNodePeerTransportFactory(lan: [
      StubPeerTransport(kind: .lan, responses: [], connectError: PeerTransportError.directConnectionUnavailable)
    ], webRTC: [stalled, good])
    let store = NodeConnectionStore(accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(), transportFactory: factory, initialSyncTimeout: .milliseconds(150))
    let watchdog = Task {
      try await Task.sleep(for: .seconds(6))
      store.disconnect()
    }
    defer { watchdog.cancel() }
    try await store.connect(to: .fixture(id: "mini"))
    defer { store.disconnect() }
    XCTAssertEqual(store.selectedNode?.id, descriptor.id)
    let closed = await stalled.closeReasons
    XCTAssertEqual(closed, [.transportFailure])
  }

  func testPublicSlowPathDoesNotBlockReadyAlternative() async throws {
    let stalled = StubPeerTransport(kind: .webRTC, responses: [])
    let descriptor = NodeDescriptor(id: UUID(), name: "Backup", version: "1.1")
    let ready = StubPeerTransport(kind: .webRTC, responses: [
      .status(NodeStatusResponse(descriptor: descriptor)), .tasks([])
    ])
    let factory = QueuedNodePeerTransportFactory(lan: [
      StubPeerTransport(kind: .lan, responses: [], connectError: PeerTransportError.directConnectionUnavailable)
    ], webRTC: [stalled, ready])
    let store = NodeConnectionStore(accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(), transportFactory: factory, initialSyncTimeout: .seconds(12))
    let watchdog = Task {
      try await Task.sleep(for: .seconds(10))
      store.disconnect()
    }
    defer { watchdog.cancel(); store.disconnect() }
    try await store.connect(to: .fixture(id: "mini"))
    XCTAssertEqual(store.selectedNode?.id, descriptor.id)
    let requests = await ready.sentEnvelopes()
    XCTAssertEqual(requests.count, 2)
  }

  func testPublicRetryStopsAfterSecondTimeout() async throws {
    let session = StubDesktopAccountPeerSession()
    let factory = RecordingNodePeerTransportFactory(
      lan: StubPeerTransport(kind: .lan, responses: [], connectError: PeerTransportError.directConnectionUnavailable),
      webRTC: StubPeerTransport(kind: .webRTC, responses: [], connectError: URLError(.timedOut))
    )
    let store = NodeConnectionStore(accountSession: session, discovery: NodeDiscoveryService(), transportFactory: factory)
    do {
      try await store.connect(to: .fixture(id: "mini"))
      XCTFail("Expected final timeout")
    } catch let error as URLError {
      XCTAssertEqual(error.code, .timedOut)
    }
    XCTAssertEqual(session.createdPeerSessionNodeIDs.count, 2)
    XCTAssertNil(store.connectionKind)
  }

  func testTimeoutAndOfflineAreNotGenericDirectFailures() {
    let strings = AppStrings(language: .simplifiedChinese)
    XCTAssertTrue(localizedNodeErrorMessage(URLError(.timedOut), using: strings).contains("超时"))
    XCTAssertTrue(localizedNodeErrorMessage(PeerTransportError.notConnected, using: strings).contains("离线"))
  }

  func testUnavailableWebRTCPeerSurfacesDirectConnectionUnavailable() async throws {
    let lan = StubPeerTransport(
      kind: .lan,
      responses: [],
      connectError: PeerTransportError.directConnectionUnavailable
    )
    let webRTC = StubPeerTransport(
      kind: .webRTC,
      responses: [],
      connectError: PeerTransportError.directConnectionUnavailable
    )
    let store = NodeConnectionStore(
      accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(lan: lan, webRTC: webRTC),
      pollInterval: .seconds(60)
    )

    do {
      try await store.connect(to: .fixture(id: "offline-node"))
      XCTFail("Expected direct peer unavailability.")
    } catch let error as NodeConnectionStoreError {
      XCTAssertEqual(error, .directConnectionUnavailable)
    }

    XCTAssertEqual(store.connectionState, .disconnected("A direct connection to this Node is unavailable."))
    XCTAssertFalse(store.isRemoteMode)
    XCTAssertNil(store.endpoint)
    XCTAssertNil(store.connectionKind)
  }

  func testAccountSessionRefreshesExpiredAccessOnlyInMemoryBeforeCreatingTicket() async throws {
    let service = RecordingDesktopAccountService()
    let credentials = MemoryDesktopAccountCredentials()
    let session = AccountSessionStore(
      service: service,
      credentialStore: credentials,
      deviceName: "Test Desktop",
      appVersion: "1.0"
    )
    await session.signIn(email: "owner@example.com", password: "Password!")

    let authorization = try await session.createPeerSession(nodeInstallationID: "node-server-id")

    XCTAssertEqual(authorization.accessToken, "refreshed-memory-access")
    XCTAssertEqual(authorization.controllerInstallationID, "desktop-server-id")
    XCTAssertEqual(authorization.ticket, PeerSessionTicket(serialized: "fresh-ticket"))
    XCTAssertEqual(credentials.saved?.installationID, "desktop-local-id")
    XCTAssertEqual(credentials.saved?.refreshToken, "rotated-refresh")
    let requests = await service.peerSessionRequests()
    XCTAssertEqual(requests, [
      AccountPeerSessionRequest(
        controllerInstallationID: "desktop-server-id",
        nodeInstallationID: "node-server-id"
      ),
    ])

    session.signOut()

    XCTAssertNil(credentials.saved)
    do {
      _ = try await session.createPeerSession(nodeInstallationID: "node-server-id")
      XCTFail("Signing out must clear the in-memory access token and installation authorization.")
    } catch let error as PeerProtocolError {
      XCTAssertEqual(error, .unauthorized)
    }
  }

  func testDisconnectWinsWhilePeerTicketRequestIsSuspended() async {
    let account = SuspendedDesktopAccountPeerSession()
    let lan = StubPeerTransport(
      kind: .lan,
      responses: [.status(NodeStatusResponse(descriptor: .init(id: UUID(), name: "Late Node", version: "1.0"))), .tasks([])]
    )
    let store = NodeConnectionStore(
      accountSession: account,
      discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(
        lan: lan,
        webRTC: StubPeerTransport(kind: .webRTC, responses: [])
      ),
      pollInterval: .seconds(60)
    )
    let connection = Task { try await store.connect(to: .fixture(id: "late-node")) }
    await account.waitUntilRequested(nodeID: "late-node")

    store.disconnect()
    account.resume(nodeID: "late-node")

    do {
      try await connection.value
      XCTFail("A disconnected connection attempt must not restore remote state.")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertEqual(store.connectionState, .local)
    XCTAssertFalse(store.isRemoteMode)
    XCTAssertNil(store.connectionKind)
    XCTAssertNil(store.endpoint)
    XCTAssertNil(store.selectedNode)
  }

  func testDisconnectClearsSummariesAndInstagramNeverShowsYouTube() async throws {
    let row = WebsiteAuthorizationSummary(site: .instagram, source: .safari, state: .challenge)
    let lan = StubPeerTransport(kind: .lan, responses: [
      .status(NodeStatusResponse(descriptor: .init(id: UUID(), name: "Mini", version: "1"),
        websiteAuthorizationSummaries: [row])), .tasks([])
    ])
    let store = NodeConnectionStore(accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(), transportFactory: RecordingNodePeerTransportFactory(
        lan: lan, webRTC: StubPeerTransport(kind: .webRTC, responses: [])), pollInterval: .seconds(60))
    try await store.connect(to: .fixture(id: "mini"))
    XCTAssertEqual(store.summary(for: URL(string: "https://www.instagram.com/reel/abc")!), row)
    XCTAssertNil(store.summary(for: URL(string: "https://instagram.com.example/")!))
    store.disconnect()
    XCTAssertTrue(store.websiteSummaries.isEmpty)
  }

  func testNewerConnectionWinsWhenOlderTicketRequestResumesLast() async throws {
    let account = SuspendedDesktopAccountPeerSession()
    let secondDescriptor = NodeDescriptor(id: UUID(), name: "Second Node", version: "1.0")
    let firstDescriptor = NodeDescriptor(id: UUID(), name: "First Node", version: "1.0")
    let secondTransport = StubPeerTransport(
      kind: .lan,
      responses: [.status(NodeStatusResponse(descriptor: secondDescriptor)), .tasks([])]
    )
    let firstTransport = StubPeerTransport(
      kind: .lan,
      responses: [.status(NodeStatusResponse(descriptor: firstDescriptor,
        websiteAuthorizationSummaries: [.init(site: .x, source: .safari, state: .challenge)])), .tasks([])]
    )
    let store = NodeConnectionStore(
      accountSession: account,
      discovery: NodeDiscoveryService(),
      transportFactory: QueuedNodePeerTransportFactory(lan: [secondTransport, firstTransport]),
      pollInterval: .seconds(60)
    )
    let firstConnection = Task { try await store.connect(to: .fixture(id: "first-node")) }
    await account.waitUntilRequested(nodeID: "first-node")
    let secondConnection = Task { try await store.connect(to: .fixture(id: "second-node")) }
    await account.waitUntilRequested(nodeID: "second-node")

    account.resume(nodeID: "second-node")
    try await secondConnection.value
    account.resume(nodeID: "first-node")

    do {
      try await firstConnection.value
      XCTFail("The superseded connection must be cancelled.")
    } catch {
      XCTAssertTrue(error is CancellationError)
    }
    XCTAssertTrue(store.isRemoteMode)
    XCTAssertEqual(store.selectedNode, secondDescriptor)
    XCTAssertEqual(store.websiteSummaries.map(\.site), [.youtube])
    XCTAssertNil(store.summary(for: URL(string: "https://instagram.com/")!))
    XCTAssertEqual(store.connectionKind, .lan)
  }

  func testUnexpectedTransportCloseClearsAllRemoteConnectionState() async throws {
    let descriptor = NodeDescriptor(id: UUID(), name: "Studio Node", version: "1.0")
    let lan = StubPeerTransport(
      kind: .lan,
      responses: [.status(NodeStatusResponse(descriptor: descriptor)), .tasks([])]
    )
    let store = NodeConnectionStore(
      accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(
        lan: lan,
        webRTC: StubPeerTransport(kind: .webRTC, responses: [])
      ),
      pollInterval: .seconds(60)
    )
    try await store.connect(to: .fixture(id: "node-server-id"))

    await lan.emitClose(.transportFailure)
    for _ in 0..<100 where store.isRemoteMode {
      await Task.yield()
    }

    XCTAssertFalse(store.isRemoteMode)
    XCTAssertNil(store.connectionKind)
    XCTAssertNil(store.endpoint)
    XCTAssertNil(store.selectedNode)
    XCTAssertTrue(store.tasks.isEmpty)
    XCTAssertTrue(localizedNodeErrorMessage(store.lastError, using: AppStrings(language: .simplifiedChinese)).contains("断开"))
    XCTAssertEqual(store.connectionState, .disconnected("The connection to the Node was lost."))
    let closeReasons = await lan.closeReasons
    XCTAssertEqual(closeReasons, [.transportFailure])
  }

  func testRetryResynchronizesBrowserSessionBeforeRemoteAction() async throws {
    let taskID = UUID()
    let descriptor = NodeDescriptor(id: UUID(), name: "Studio Node", version: "1.0")
    let failedTask = NodeTaskSnapshot(
      id: taskID,
      sourceURL: URL(string: "https://www.youtube.com/watch?v=test")!,
      state: .failed,
      title: "YouTube",
      selectedFormatID: nil,
      progress: nil,
      downloadSpeed: nil,
      failureMessage: "Sign in to confirm you are not a bot",
      outputRelativePath: nil,
      destinationID: UUID()
    )
    let lan = StubPeerTransport(
      kind: .lan,
      responses: [
        .status(NodeStatusResponse(descriptor: descriptor, siteAuthorizations: [.connectedYouTubeReady])),
        .tasks([failedTask]),
        .acknowledged,
        .acknowledged,
      ]
    )
    let provider = StubBrowserSessionProvider()
    let store = NodeConnectionStore(
      accountSession: StubDesktopAccountPeerSession(),
      browserSessionProvider: provider,
      discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(
        lan: lan,
        webRTC: StubPeerTransport(kind: .webRTC, responses: [])
      ),
      pollInterval: .seconds(60)
    )
    store.setBrowserSessionSyncEnabled(true)

    try await store.connect(to: .fixture(id: "node-server-id"))
    try await store.perform(.retry, taskID: taskID)

    let requests = await lan.sentEnvelopes()
    XCTAssertTrue(requests.contains { envelope in
      if case .request(.browserSessionEnvelopeUpload) = envelope.payload { return true }
      return false
    })
    XCTAssertTrue(requests.contains { envelope in
      if case .request(.taskAction(_, let request)) = envelope.payload {
        return request.action == .retry
      }
      return false
    })
  }

  func testRetryStillReachesNodeWhenBrowserSessionRefreshTimesOut() async throws {
    let taskID = UUID()
    let descriptor = NodeDescriptor(id: UUID(), name: "Studio Node", version: "1.0")
    let failedTask = NodeTaskSnapshot(
      id: taskID,
      sourceURL: URL(string: "https://www.youtube.com/watch?v=test")!,
      state: .failed,
      title: "YouTube",
      selectedFormatID: nil,
      progress: nil,
      downloadSpeed: nil,
      failureMessage: "Previous attempt failed",
      outputRelativePath: nil,
      destinationID: UUID()
    )
    let lan = StubPeerTransport(
      kind: .lan,
      responses: [
        .status(NodeStatusResponse(descriptor: descriptor, siteAuthorizations: [.connectedYouTubeReady])),
        .tasks([failedTask]),
        .acknowledged,
      ]
    )
    let store = NodeConnectionStore(
      accountSession: StubDesktopAccountPeerSession(),
      browserSessionProvider: FailingBrowserSessionProvider(error: .timedOut),
      discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(
        lan: lan,
        webRTC: StubPeerTransport(kind: .webRTC, responses: [])
      ),
      pollInterval: .seconds(60)
    )
    store.setBrowserSessionSyncEnabled(true)

    try await store.connect(to: .fixture(id: "node-server-id"))
    do {
      try await store.perform(.retry, taskID: taskID)
      XCTFail("Connected-session synchronization failure must prevent retry.")
    } catch let error as BrowserSessionProviderError {
      XCTAssertEqual(error, .timedOut)
    }

    let requests = await lan.sentEnvelopes()
    XCTAssertFalse(requests.contains { envelope in
      if case .request(.taskAction(_, let request)) = envelope.payload {
        return request.action == .retry
      }
      return false
    })
    XCTAssertEqual(
      store.lastErrorMessage,
      "Reading the browser session took too long. Please close any browser security prompt and try again."
    )
  }

  func testEnqueueStillReachesNodeWhenBrowserSessionRefreshTimesOut() async throws {
    let destinationID = UUID()
    let createdTaskID = UUID()
    let descriptor = NodeDescriptor(id: UUID(), name: "Studio Node", version: "1.0")
    let createdTask = NodeTaskSnapshot(
      id: createdTaskID,
      sourceURL: URL(string: "https://www.youtube.com/watch?v=test")!,
      state: .inspecting,
      title: "YouTube",
      selectedFormatID: nil,
      progress: nil,
      downloadSpeed: nil,
      failureMessage: nil,
      outputRelativePath: nil,
      destinationID: destinationID
    )
    let lan = StubPeerTransport(
      kind: .lan,
      responses: [
        .status(NodeStatusResponse(
          descriptor: descriptor,
          defaultDestinationID: destinationID,
          destinations: [NodeDestination(id: destinationID, name: "Downloads")],
          siteAuthorizations: [.connectedYouTubeReady]
        )),
        .tasks([]),
        .task(createdTask),
      ]
    )
    let store = NodeConnectionStore(
      accountSession: StubDesktopAccountPeerSession(),
      browserSessionProvider: FailingBrowserSessionProvider(error: .timedOut),
      discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(
        lan: lan,
        webRTC: StubPeerTransport(kind: .webRTC, responses: [])
      ),
      pollInterval: .seconds(60)
    )
    store.setBrowserSessionSyncEnabled(true)

    try await store.connect(to: .fixture(id: "node-server-id"))
    store.selectDestination(id: destinationID)
    do {
      try await store.enqueue(URL(string: "https://www.youtube.com/watch?v=test")!)
      XCTFail("Connected-session synchronization failure must prevent task creation.")
    } catch let error as BrowserSessionProviderError {
      XCTAssertEqual(error, .timedOut)
    }

    let requests = await lan.sentEnvelopes()
    XCTAssertFalse(requests.contains { envelope in
      if case .request(.createTask) = envelope.payload { return true }
      return false
    })
    XCTAssertTrue(store.tasks.isEmpty)
    XCTAssertEqual(
      store.lastErrorMessage,
      "Reading the browser session took too long. Please close any browser security prompt and try again."
    )
  }

  func testNodeBrowserReadyDoesNotExportControllerCookies() async throws {
    let destinationID = UUID()
    let descriptor = NodeDescriptor(id: UUID(), name: "Studio Node", version: "1.0")
    let createdTask = NodeTaskSnapshot(
      id: UUID(),
      sourceURL: URL(string: "https://www.youtube.com/watch?v=test")!,
      state: .inspecting,
      title: "YouTube",
      selectedFormatID: nil,
      progress: nil,
      downloadSpeed: nil,
      failureMessage: nil,
      outputRelativePath: nil,
      destinationID: destinationID
    )
    let lan = StubPeerTransport(
      kind: .lan,
      responses: [
        .status(NodeStatusResponse(
          descriptor: descriptor,
          defaultDestinationID: destinationID,
          destinations: [NodeDestination(id: destinationID, name: "Downloads")],
          siteAuthorizations: [.nodeYouTubeReady]
        )),
        .tasks([]),
        .task(createdTask),
      ]
    )
    let store = NodeConnectionStore(
      accountSession: StubDesktopAccountPeerSession(),
      browserSessionProvider: FailingBrowserSessionProvider(error: .timedOut),
      discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(
        lan: lan,
        webRTC: StubPeerTransport(kind: .webRTC, responses: [])
      ),
      pollInterval: .seconds(60)
    )
    store.setBrowserSessionSyncEnabled(true)

    try await store.connect(to: .fixture(id: "node-server-id"))
    try await store.enqueue(URL(string: "https://www.youtube.com/watch?v=test")!)

    let requests = await lan.sentEnvelopes()
    XCTAssertFalse(requests.contains { envelope in
      if case .request(.browserSessionEnvelopeUpload) = envelope.payload { return true }
      return false
    })
    XCTAssertTrue(requests.contains { envelope in
      if case .request(.createTask) = envelope.payload { return true }
      return false
    })
  }

  func testNodeBrowserNeedsLoginBlocksYouTubeWithoutCreatingTask() async throws {
    let destinationID = UUID()
    let descriptor = NodeDescriptor(id: UUID(), name: "Studio Node", version: "1.0")
    let lan = StubPeerTransport(
      kind: .lan,
      responses: [
        .status(NodeStatusResponse(
          descriptor: descriptor,
          defaultDestinationID: destinationID,
          destinations: [NodeDestination(id: destinationID, name: "Downloads")],
          siteAuthorizations: [.nodeYouTubeNeedsLogin]
        )),
        .tasks([]),
      ]
    )
    let store = NodeConnectionStore(
      accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(
        lan: lan,
        webRTC: StubPeerTransport(kind: .webRTC, responses: [])
      ),
      pollInterval: .seconds(60)
    )

    try await store.connect(to: .fixture(id: "node-server-id"))
    do {
      try await store.enqueue(URL(string: "https://www.youtube.com/watch?v=test")!)
      XCTFail("A Node without local browser authorization must reject the task before createTask.")
    } catch let error as NodeConnectionStoreError {
      XCTAssertEqual(error, .nodeBrowserLoginRequired)
    }

    let requests = await lan.sentEnvelopes()
    XCTAssertFalse(requests.contains { envelope in
      if case .request(.createTask) = envelope.payload { return true }
      return false
    })
  }

  func testNonYouTubePublicTaskIgnoresMissingYouTubeAuthorization() async throws {
    let destinationID = UUID()
    let descriptor = NodeDescriptor(id: UUID(), name: "Studio Node", version: "1.0")
    let task = NodeTaskSnapshot(
      id: UUID(), sourceURL: URL(string: "https://x.com/example/status/1")!, state: .inspecting,
      title: "X", selectedFormatID: nil, progress: nil, downloadSpeed: nil,
      failureMessage: nil, outputRelativePath: nil, destinationID: destinationID
    )
    let lan = StubPeerTransport(kind: .lan, responses: [
      .status(NodeStatusResponse(
        descriptor: descriptor, defaultDestinationID: destinationID,
        destinations: [NodeDestination(id: destinationID, name: "Downloads")]
      )),
      .tasks([]), .task(task),
    ])
    let store = NodeConnectionStore(
      accountSession: StubDesktopAccountPeerSession(),
      discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(
        lan: lan, webRTC: StubPeerTransport(kind: .webRTC, responses: [])
      ), pollInterval: .seconds(60)
    )
    try await store.connect(to: .fixture(id: "node-server-id"))
    XCTAssertEqual(store.youtubeAuthorizationStatus.policy, .nodeBrowser)
    XCTAssertEqual(store.youtubeAuthorizationStatus.state, .unknown)
    try await store.enqueue(URL(string: "https://x.com/example/status/1")!)
    XCTAssertEqual(store.tasks.map(\.id), [task.id])
  }

  func testNonYouTubeTaskKeepsBestEffortSessionRefreshWhenExporterFails() async throws {
    let destinationID = UUID()
    let descriptor = NodeDescriptor(id: UUID(), name: "Studio Node", version: "1.0")
    let task = NodeTaskSnapshot(
      id: UUID(), sourceURL: URL(string: "https://www.instagram.com/p/example/")!, state: .inspecting,
      title: "Instagram", selectedFormatID: nil, progress: nil, downloadSpeed: nil,
      failureMessage: nil, outputRelativePath: nil, destinationID: destinationID
    )
    let lan = StubPeerTransport(kind: .lan, responses: [
      .status(NodeStatusResponse(
        descriptor: descriptor, defaultDestinationID: destinationID,
        destinations: [NodeDestination(id: destinationID, name: "Downloads")],
        siteAuthorizations: [.connectedYouTubeReady]
      )),
      .tasks([]), .task(task),
    ])
    let store = NodeConnectionStore(
      accountSession: StubDesktopAccountPeerSession(),
      browserSessionProvider: FailingBrowserSessionProvider(error: .timedOut),
      discovery: NodeDiscoveryService(),
      transportFactory: RecordingNodePeerTransportFactory(
        lan: lan, webRTC: StubPeerTransport(kind: .webRTC, responses: [])
      ), pollInterval: .seconds(60)
    )
    store.setBrowserSessionSyncEnabled(true)
    try await store.connect(to: .fixture(id: "node-server-id"))
    try await store.enqueue(URL(string: "https://www.instagram.com/p/example/")!)
    XCTAssertEqual(store.tasks.map(\.id), [task.id])
  }

  func testNativeWebSessionKeepsGoogleAuthCookiesAndFiltersUnrelatedDomains() {
    let cookies = [
      NodeBrowserSessionCookie(domain: ".youtube.com", name: "SID", value: "youtube", path: "/", secure: true, expirationDate: nil),
      NodeBrowserSessionCookie(domain: ".accounts.google.com", name: "SID", value: "google", path: "/", secure: true, expirationDate: nil),
      NodeBrowserSessionCookie(domain: ".googleusercontent.com", name: "SID", value: "other", path: "/", secure: true, expirationDate: nil),
    ]

    let filtered = MacOSWebSessionProvider.filter(cookies, to: ["youtube.com", "youtu.be", "google.com"])

    XCTAssertEqual(filtered.map(\.domain), [".youtube.com", ".accounts.google.com"])
  }
}

private extension NodeSiteAuthorizationStatus {
  static var nodeYouTubeReady: Self {
    Self(site: .youTube, policy: .nodeBrowser, state: .ready, checkedAt: nil)
  }

  static var nodeYouTubeNeedsLogin: Self {
    Self(site: .youTube, policy: .nodeBrowser, state: .needsBrowserLogin, checkedAt: nil)
  }

  static var connectedYouTubeReady: Self {
    Self(site: .youTube, policy: .connectedClientSession, state: .ready, checkedAt: nil)
  }
}

@MainActor
private final class StubDesktopAccountPeerSession: DesktopAccountPeerSessionProviding {
  var timeoutOnRequest: Int?
  private(set) var createdPeerSessionNodeIDs: [String] = []

  func nodeInstallations() async throws -> [AccountNodeInstallation] { [] }

  func createPeerSession(nodeInstallationID: String) async throws -> DesktopPeerSessionAuthorization {
    createdPeerSessionNodeIDs.append(nodeInstallationID)
    if createdPeerSessionNodeIDs.count == timeoutOnRequest { throw URLError(.timedOut) }
    return DesktopPeerSessionAuthorization(
      ticket: PeerSessionTicket(serialized: createdPeerSessionNodeIDs.count == 1
        ? "signed-peer-ticket" : "new-ticket-\(createdPeerSessionNodeIDs.count)"),
      accessToken: "memory-only-access-token",
      controllerInstallationID: "desktop-server-id"
    )
  }
}

private final class StubBrowserSessionProvider: BrowserSessionProviding, @unchecked Sendable {
  func snapshot(domains: Set<String>, now: Date) async throws -> BrowserSessionSnapshot {
    try BrowserSessionSnapshot(cookies: [
      NodeBrowserSessionCookie(
        domain: ".youtube.com",
        name: "SID",
        value: "native-session",
        path: "/",
        secure: true,
        expirationDate: now.addingTimeInterval(3600).timeIntervalSince1970
      ),
    ], source: "test")
  }
}

private final class FailingBrowserSessionProvider: BrowserSessionProviding, @unchecked Sendable {
  private let error: BrowserSessionProviderError

  init(error: BrowserSessionProviderError) {
    self.error = error
  }

  func snapshot(domains: Set<String>, now: Date) async throws -> BrowserSessionSnapshot {
    throw error
  }
}

@MainActor
private final class RecordingNodePeerTransportFactory: NodePeerTransportBuilding {
  let lan: any PeerTransporting
  let webRTC: any PeerTransporting
  private(set) var creationOrder: [PeerTransportKind] = []

  init(lan: any PeerTransporting, webRTC: any PeerTransporting) {
    self.lan = lan
    self.webRTC = webRTC
  }

  func makeLANTransport(for discoveredNode: DiscoveredNode?) -> any PeerTransporting {
    creationOrder.append(.lan)
    return lan
  }

  func makeWebRTCTransport(authorization: DesktopPeerSessionAuthorization) throws -> any PeerTransporting {
    creationOrder.append(.webRTC)
    return webRTC
  }
}

@MainActor
private final class QueuedNodePeerTransportFactory: NodePeerTransportBuilding {
  var tcp: (any PeerTransporting)?
  var backups: [any PeerTransporting] = []
  func makeTCPBackup(authorization: DesktopPeerSessionAuthorization) throws -> (any PeerTransporting)? {
    if !backups.isEmpty { return backups.removeFirst() }
    return tcp
  }
  private var lan: [any PeerTransporting]
  private var webRTC: [any PeerTransporting]

  init(lan: [any PeerTransporting], webRTC: [any PeerTransporting] = []) {
    self.lan = lan
    self.webRTC = webRTC
  }

  func makeLANTransport(for discoveredNode: DiscoveredNode?) -> any PeerTransporting {
    lan.removeFirst()
  }

  func makeWebRTCTransport(authorization: DesktopPeerSessionAuthorization) throws -> any PeerTransporting {
    guard !webRTC.isEmpty else { throw PeerTransportError.directConnectionUnavailable }
    return webRTC.removeFirst()
  }
}

@MainActor
private final class SuspendedDesktopAccountPeerSession: DesktopAccountPeerSessionProviding {
  private var requestedNodeIDs: Set<String> = []
  private var continuations: [String: CheckedContinuation<DesktopPeerSessionAuthorization, Error>] = [:]

  func nodeInstallations() async throws -> [AccountNodeInstallation] { [] }

  func createPeerSession(nodeInstallationID: String) async throws -> DesktopPeerSessionAuthorization {
    requestedNodeIDs.insert(nodeInstallationID)
    return try await withCheckedThrowingContinuation { continuation in
      continuations[nodeInstallationID] = continuation
    }
  }

  func waitUntilRequested(nodeID: String) async {
    while !requestedNodeIDs.contains(nodeID) {
      await Task.yield()
    }
  }

  func resume(nodeID: String) {
    continuations.removeValue(forKey: nodeID)?.resume(returning: DesktopPeerSessionAuthorization(
      ticket: PeerSessionTicket(serialized: "ticket-\(nodeID)"),
      accessToken: "memory-only-access-token",
      controllerInstallationID: "desktop-server-id"
    ))
  }
}

private extension AccountNodeInstallation {
  static func fixture(id: String) -> Self {
    Self(id: id, displayName: "Node", deviceType: "node", appVersion: "1.0", status: "active")
  }
}

private actor RecordingDesktopAccountService: AccountServicing {
  private var peerRequests: [AccountPeerSessionRequest] = []

  func login(email: String, password: String) async throws -> AccountTokenResponse {
    AccountTokenResponse(accessToken: "initial-memory-access", tokenType: "Bearer", expiresIn: 0, refreshToken: nil)
  }

  func activateInstallation(
    accessToken: String,
    request: AccountInstallationActivationRequest
  ) async throws -> AccountActivationResponse {
    AccountActivationResponse(
      id: "desktop-server-id",
      installationID: "desktop-local-id",
      deviceType: "desktop",
      status: "active",
      refreshToken: "installation-refresh"
    )
  }

  func refresh(refreshToken: String) async throws -> AccountTokenResponse {
    AccountTokenResponse(
      accessToken: "refreshed-memory-access",
      tokenType: "Bearer",
      expiresIn: 900,
      refreshToken: "rotated-refresh"
    )
  }

  func profile(accessToken: String) async throws -> AccountProfile {
    AccountProfile(email: "owner@example.com", role: "user")
  }

  func createPeerSession(
    accessToken: String,
    controllerInstallationID: String,
    nodeInstallationID: String
  ) async throws -> AccountPeerSessionResponse {
    guard accessToken == "refreshed-memory-access" else {
      throw AccountClientError.invalidResponse
    }
    peerRequests.append(AccountPeerSessionRequest(
      controllerInstallationID: controllerInstallationID,
      nodeInstallationID: nodeInstallationID
    ))
    return AccountPeerSessionResponse(ticket: "fresh-ticket", expiresIn: 90)
  }

  func peerSessionRequests() -> [AccountPeerSessionRequest] { peerRequests }
}

@MainActor
private final class MemoryDesktopAccountCredentials: AccountSessionCredentialStoring {
  var saved: StoredAccountSession?

  func load() throws -> StoredAccountSession? { saved }
  func save(_ session: StoredAccountSession) throws { saved = session }
  func remove() throws { saved = nil }
}
