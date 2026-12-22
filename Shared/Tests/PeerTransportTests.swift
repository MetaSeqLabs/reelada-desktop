// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest
@testable import ClipRayCore

final class PeerTransportTests: XCTestCase {
  func testReverseTCPMutualTLS() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let dirs = ["studio","mini"].map { root.appendingPathComponent($0) }
    for dir in dirs {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let p = Process()
      p.currentDirectoryURL = dir
      p.executableURL = URL(fileURLWithPath: "/bin/sh")
      p.arguments = ["-ec", """
      umask 077
      /usr/bin/openssl genrsa -out temp.pem 2048
      /usr/bin/openssl rsa -in temp.pem -outform DER -out key.der
      /usr/bin/openssl req -x509 -new -key temp.pem -outform DER -out cert.der -days 1 -subj /CN=\(dir.lastPathComponent)
      """]
      try p.run()
      p.waitUntilExit()
      XCTAssertEqual(p.terminationStatus, 0)
    }
    for i in 0...1 {
      try FileManager.default.copyItem(at: dirs[1-i].appendingPathComponent("cert.der"),
                                        to: dirs[i].appendingPathComponent("peer.der"))
    }
    func make(_ i: Int, _ port: UInt16) throws -> ReverseTCPTransport {
      try ReverseTCPTransport(listener: i == 0, directory: dirs[i], host: "127.0.0.1", port: port)
    }
    // Let the kernel reserve the port until the actual listener accepts a peer.
    func listen(_ transport: ReverseTCPTransport) async throws -> (UInt16, Task<Void, Error>) {
      let signal = AsyncStream<UInt16>.makeStream()
      let worker = Task {
        defer { signal.continuation.finish() }
        try await transport.connect(ticket: .init(serialized: "first")) { port in
          signal.continuation.yield(port)
        }
      }
      var iterator = signal.stream.makeAsyncIterator()
      guard let port = await iterator.next() else {
        if Task.isCancelled { worker.cancel() }
        try await worker.value
        throw PeerTransportError.notConnected
      }
      return (port, worker)
    }
    XCTAssertThrowsError(try make(1, 0))
    let occupied = try make(0, 0)
    let (busyPort, waiting) = try await listen(occupied)
    defer { waiting.cancel() }
    let duplicate = try make(0, busyPort)
    do {
      try await duplicate.connect(ticket: .init(serialized: "busy"))
      XCTFail("duplicate listener accepted")
    } catch let error as POSIXError { XCTAssertEqual(error.code, .EADDRINUSE) }
    waiting.cancel()
    do { try await waiting.value; XCTFail() } catch PeerTransportError.directConnectionUnavailable {}

    func exercise(_ match: Bool, wrongPin: Bool = false) async throws {
      let a = try make(0, 0)
      let (port, left) = try await listen(a)
      defer { left.cancel() }
      let b = try make(1, port)
      async let right: Void = b.connect(ticket: .init(serialized: match ? "first" : "wrong"))
      if !match || wrongPin {
        do { try await left.value; XCTFail("accepted invalid peer") }
        catch PeerTransportError.unauthorized {}
        return
      }
      try await right
      try await left.value
      try await a.send(Data([11,22]))
      let received = try await withThrowingTaskGroup(of: PeerTransportEvent?.self) { group in
        defer { group.cancelAll() }
        group.addTask {
          var it = b.events.makeAsyncIterator()
          return await it.next()
        }
        group.addTask {
          try await Task.sleep(for: .seconds(5))
          throw URLError(.timedOut)
        }
        return try await group.next() ?? nil
      }
      XCTAssertEqual(received, .data(Data([11,22])))
      await a.close(reason: .completed)
      await b.close(reason: .completed)
    }
    try await exercise(true)
    try await exercise(false)
    try Data(contentsOf: dirs[0].appendingPathComponent("cert.der")).write(to: dirs[0].appendingPathComponent("peer.der"))
    try await exercise(true, wrongPin: true)
  }
  func testTCPBoundsAndPartialFrames() throws {
    var frames = TCPFrames()
    XCTAssertEqual(try frames.feed(Data([0,0,0])), [])
    XCTAssertEqual(try frames.feed(Data([2,1])), [])
    XCTAssertEqual(try frames.feed(Data([2,0,0,0,1,3])), [Data([1,2]),Data([3])])
    XCTAssertThrowsError(try frames.feed(Data([0,4,0,1])))
    XCTAssertNil(ReverseTCPTransport.configured(listener: true, directory: URL(fileURLWithPath: "/nonexistent")))
  }

  func testAnswererRetriesTransientNativeStartupBeforeSignaling() async throws {
    let peer = RecordingWebRTCPeerConnection(failFirstStart: true)
    let offer = WebRTCSignalingEnvelope(type: .offer,
      sdp: "v=0\r\na=fingerprint:sha-256 offer\r\na=candidate:1 1 udp 1 192.0.2.1 9 typ host\r\n")
    let signaling = RecordingWebRTCSignaling(inbound: [offer])
    let transport = WebRTCPeerTransport(role: .answerer, peerConnection: peer, signaling: signaling)
    try await transport.connect(ticket: .init(serialized: "signed-ticket"))
    let sent = await signaling.sentEnvelopes()
    XCTAssertEqual(sent.map(\.type), [.answer])
  }
  func testPeerResponseCompressionIsNegotiatedAndBounded() throws {
    var reply = PeerRPCEnvelope.response(.tasks([]), requestID: UUID())
    reply.removedTaskIDs = Array(repeating: UUID(), count: 500)
    let raw = try reply.encodedData()
    // JSON object key order is unspecified. Verify a legacy decoder reads it.
    let legacy = try reply.responseData(compress: false)
    XCTAssertEqual(try JSONDecoder().decode(PeerRPCEnvelope.self, from: legacy), reply)
    let compact = try reply.responseData(compress: true)
    XCTAssertLessThan(compact.count, raw.count / 3)
    XCTAssertEqual(try PeerRPCEnvelope.decode(compact), reply)
    XCTAssertThrowsError(try PeerRPCEnvelope.decode(Data(compact.prefix(4))))
    reply.removedTaskIDs = Array(repeating: UUID(), count: 8000)
    XCTAssertThrowsError(try reply.responseData(compress: true))
  }

  func testPublicOnlyRejectsLANAndRelayCandidates() throws {
    let host = "v=0\r\na=candidate:1 1 udp 10 192.168.1.15 1234 typ host\r\n"
    let publicLine = "a=candidate:2 1 udp 8 8.8.8.8 4567 typ srflx\r\n"
    XCTAssertThrowsError(try WebRTCPeerTransport.publicSDP(host))
    XCTAssertFalse(WebRTCPeerTransport.canPublishEarly(host, publicMode: true))
    XCTAssertFalse(WebRTCPeerTransport.canPublishEarly(host + publicLine, publicMode: false))
    XCTAssertTrue(WebRTCPeerTransport.canPublishEarly(host + publicLine, publicMode: true))
    XCTAssertThrowsError(try WebRTCPeerTransport.publicSDP(publicLine.replacingOccurrences(of: "srflx", with: "relay")))
    XCTAssertThrowsError(try WebRTCPeerTransport.publicSDP(publicLine.replacingOccurrences(of: "8.8", with: "192.168")))
    XCTAssertEqual(try WebRTCPeerTransport.publicSDP(host + publicLine), "v=0\r\n" + publicLine)
  }

  func testSelectorTriesLANBeforeWebRTCAndFallsBackOnlyWhenDirectLANIsUnavailable() async throws {
    let order = CallOrder()
    let lan = StubPeerTransport(kind: .lan, connectError: PeerTransportError.directConnectionUnavailable, order: order)
    let webRTC = StubPeerTransport(kind: .webRTC, order: order)
    let selector = PeerTransportSelector(lan: lan, webRTC: webRTC)

    let selected = try await selector.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))

    XCTAssertEqual(selected, .webRTC)
    XCTAssertEqual(selector.activeKind, .webRTC)
    let calls = await order.values()
    XCTAssertEqual(calls, [.lan, .webRTC])
  }

  func testSelectorDoesNotHideLANAuthorizationFailureBehindWebRTCFallback() async {
    let order = CallOrder()
    let lan = StubPeerTransport(kind: .lan, connectError: PeerTransportError.unauthorized, order: order)
    let webRTC = StubPeerTransport(kind: .webRTC, order: order)
    let selector = PeerTransportSelector(lan: lan, webRTC: webRTC)

    do {
      _ = try await selector.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))
      XCTFail("Expected the authorization failure to be preserved")
    } catch {
      XCTAssertEqual(error as? PeerTransportError, .unauthorized)
    }
    let calls = await order.values()
    XCTAssertEqual(calls, [.lan])
    XCTAssertNil(selector.activeKind)
  }

  func testLANConnectsWithTLSAndSendsTicketAsTheOpeningFrame() async throws {
    let connection = RecordingLANConnection()
    let transport = LANPeerTransport(connection: connection)
    let ticket = PeerSessionTicket(serialized: "signed-ticket")

    try await transport.connect(ticket: ticket)
    try await transport.send(Data("rpc-request".utf8))

    let snapshot = await connection.snapshot()
    XCTAssertEqual(snapshot.connectCount, 1)
    XCTAssertEqual(snapshot.security, .tls13)
    XCTAssertEqual(snapshot.frames.count, 2)
    XCTAssertEqual(try LANPeerFrame.decode(snapshot.frames[0]), .ticket(ticket))
    XCTAssertEqual(try LANPeerFrame.decode(snapshot.frames[1]), .payload(Data("rpc-request".utf8)))
  }

  func testLANConnectionTimeoutFallsBackAsDirectConnectionUnavailable() async {
    let connection = RecordingLANConnection(connectDelayNanoseconds: 1_000_000_000)
    let transport = LANPeerTransport(connection: connection, connectionTimeoutNanoseconds: 1_000_000)

    do {
      try await transport.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))
      XCTFail("Expected a bounded LAN connection attempt")
    } catch {
      XCTAssertEqual(error as? PeerTransportError, .directConnectionUnavailable)
    }
  }

  func testWebRTCUsesSTUNOnlyNonTrickleDTLSAndOrderedReliableDataChannel() async throws {
    let peerConnection = RecordingWebRTCPeerConnection()
    let signaling = RecordingWebRTCSignaling(inbound: [
      WebRTCSignalingEnvelope(
        type: .answer,
        sdp: "v=0\r\na=fingerprint:sha-256 answer\r\na=candidate:1 1 udp 1 192.0.2.2 9 typ host\r\n"
      )
    ])
    let transport = WebRTCPeerTransport(
      role: .offerer,
      peerConnection: peerConnection,
      signaling: signaling
    )

    try await transport.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))

    let capturedConfiguration = await peerConnection.configuration()
    let configuration = try XCTUnwrap(capturedConfiguration)
    XCTAssertFalse(configuration.iceServers.isEmpty)
    XCTAssertTrue(configuration.iceServers.flatMap(\.urls).allSatisfy { $0.lowercased().hasPrefix("stun:") })
    XCTAssertTrue(configuration.iceServers.allSatisfy { $0.username == nil && $0.credential == nil })
    XCTAssertEqual(configuration.iceTransportPolicy, .all)
    XCTAssertTrue(configuration.usesDTLS)
    XCTAssertFalse(configuration.trickleICE)
    XCTAssertTrue(configuration.dataChannel.isOrdered)
    XCTAssertNil(configuration.dataChannel.maximumRetransmits)
    XCTAssertNil(configuration.dataChannel.maximumPacketLifetimeMilliseconds)

    let sent = await signaling.sentEnvelopes()
    XCTAssertEqual(sent.count, 1)
    XCTAssertEqual(sent.first?.type, .offer)
    XCTAssertTrue(sent.first?.sdp.contains("a=candidate:") == true)
    let gatheringWasComplete = await peerConnection.didWaitForICEGatheringBeforeReadingLocalDescription()
    XCTAssertTrue(gatheringWasComplete)
  }

  func testAnswererAlsoSendsOneBundledNegotiationEnvelope() async throws {
    let peerConnection = RecordingWebRTCPeerConnection()
    let signaling = RecordingWebRTCSignaling(inbound: [
      WebRTCSignalingEnvelope(
        type: .offer,
        sdp: "v=0\r\na=fingerprint:sha-256 offer\r\na=candidate:1 1 udp 1 192.0.2.1 9 typ host\r\n"
      )
    ])
    let transport = WebRTCPeerTransport(
      role: .answerer,
      peerConnection: peerConnection,
      signaling: signaling
    )

    try await transport.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))

    let sent = await signaling.sentEnvelopes()
    XCTAssertEqual(sent.count, 1)
    XCTAssertEqual(sent.first?.type, .answer)
    XCTAssertTrue(sent.first?.sdp.contains("a=candidate:") == true)
  }

  func testIncomingPartialReliableDataChannelIsRejected() {
    var gate = WebRTCDataChannelGate()
    let channel = NSObject()

    let result = gate.admit(
      ObjectIdentifier(channel),
      descriptor: WebRTCIncomingDataChannelDescriptor(
        label: "clipray-rpc-v1",
        protocolName: "clipray-peer-v1",
        isOrdered: true,
        isReliable: false,
        maximumRetransmits: 1,
        maximumPacketLifetimeMilliseconds: nil,
        isNegotiated: false
      )
    )

    XCTAssertEqual(result, .invalid)
    XCTAssertFalse(gate.accepts(ObjectIdentifier(channel)))
  }

  func testSecondIncomingDataChannelIsRejectedAndCannotDeliverFrames() {
    var gate = WebRTCDataChannelGate()
    let first = NSObject()
    let second = NSObject()
    let descriptor = WebRTCIncomingDataChannelDescriptor(
      label: "clipray-rpc-v1",
      protocolName: "clipray-peer-v1",
      isOrdered: true,
      isReliable: true,
      maximumRetransmits: nil,
      maximumPacketLifetimeMilliseconds: nil,
      isNegotiated: false
    )

    XCTAssertEqual(gate.admit(ObjectIdentifier(first), descriptor: descriptor), .accepted)
    XCTAssertEqual(gate.admit(ObjectIdentifier(second), descriptor: descriptor), .additional)
    XCTAssertTrue(gate.accepts(ObjectIdentifier(first)))
    XCTAssertFalse(gate.accepts(ObjectIdentifier(second)))
  }

  func testICEFailureReportsDirectConnectionUnavailableWithoutSendingTaskPayloadToSignaling() async {
    let peerConnection = RecordingWebRTCPeerConnection(openError: TestFailure.iceFailed)
    let signaling = RecordingWebRTCSignaling(inbound: [
      WebRTCSignalingEnvelope(
        type: .answer,
        sdp: "v=0\r\na=fingerprint:sha-256 answer\r\na=candidate:1 1 udp 1 192.0.2.2 9 typ host\r\n"
      )
    ])
    let transport = WebRTCPeerTransport(
      role: .offerer,
      peerConnection: peerConnection,
      signaling: signaling
    )

    do {
      try await transport.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))
      XCTFail("Expected ICE failure")
    } catch {
      XCTAssertEqual(error as? PeerTransportError, .directConnectionUnavailable)
    }

    let sent = await signaling.sentEnvelopes()
    XCTAssertEqual(sent.map(\.type), [.offer])
    XCTAssertTrue(sent.allSatisfy { $0.type.isNegotiationOnly })
  }

  func testAnswerWithoutBundledCandidatesFailsInsteadOfWaitingForCandidateSubmessages() async {
    let peerConnection = RecordingWebRTCPeerConnection()
    let signaling = RecordingWebRTCSignaling(inbound: [
      WebRTCSignalingEnvelope(type: .answer, sdp: "v=0\r\na=fingerprint:sha-256 answer\r\n")
    ])
    let transport = WebRTCPeerTransport(
      role: .offerer,
      peerConnection: peerConnection,
      signaling: signaling
    )

    do {
      try await transport.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))
      XCTFail("Expected a non-trickle answer to include its gathered candidates")
    } catch {
      XCTAssertEqual(error as? PeerTransportError, .directConnectionUnavailable)
    }
  }

  func testOfferWithRelayCandidateIsRejectedEvenWhenBundledAndFingerprinted() async {
    let signaling = RecordingWebRTCSignaling(inbound: [
      WebRTCSignalingEnvelope(
        type: .offer,
        sdp: "v=0\r\na=fingerprint:sha-256 offer\r\n"
          + "a=candidate:1 1 udp 1 192.0.2.1 9 typ host\r\n"
          + "a=candidate:2 1 udp 1 203.0.113.1 3478 typ relay\r\n"
      )
    ])
    let transport = WebRTCPeerTransport(
      role: .answerer,
      peerConnection: RecordingWebRTCPeerConnection(),
      signaling: signaling
    )

    do {
      try await transport.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))
      XCTFail("Expected an offer containing a relay candidate to be rejected")
    } catch {
      XCTAssertEqual(error as? PeerTransportError, .directConnectionUnavailable)
    }
  }

  func testAnswerWithRelayCandidateIsRejectedEvenWhenBundledAndFingerprinted() async {
    let signaling = RecordingWebRTCSignaling(inbound: [
      WebRTCSignalingEnvelope(
        type: .answer,
        sdp: "v=0\r\na=fingerprint:sha-256 answer\r\n"
          + "a=candidate:1 1 udp 1 192.0.2.2 9 typ host\r\n"
          + "a=candidate:2 1 udp 1 203.0.113.2 3478 typ relay\r\n"
      )
    ])
    let transport = WebRTCPeerTransport(
      role: .offerer,
      peerConnection: RecordingWebRTCPeerConnection(),
      signaling: signaling
    )

    do {
      try await transport.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))
      XCTFail("Expected an answer containing a relay candidate to be rejected")
    } catch {
      XCTAssertEqual(error as? PeerTransportError, .directConnectionUnavailable)
    }
  }

  func testRendezvousEnvelopeRejectsCandidateSubmessages() throws {
    let candidate = Data(#"{"type":"candidate","opaque":{"sdp":"candidate data"}}"#.utf8)

    XCTAssertThrowsError(try JSONDecoder().decode(WebRTCSignalingEnvelope.self, from: candidate))
  }

  func testSignalingReceiveTimeoutIsDistinctFromUnreachablePeer() async throws {
    let socket = RecordingWebRTCSocket(receiveBehavior: .waitsForCancellation)
    let client = try makeSignalingClient(socket: socket, receiveTimeoutNanoseconds: 1_000_000)
    try await client.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))

    do {
      _ = try await client.receive()
      XCTFail("Expected local negotiation receive timeout")
    } catch {
      XCTAssertEqual((error as? URLError)?.code, .timedOut)
    }
    XCTAssertEqual(socket.cancelCode(), .goingAway)
  }

  func testSignalingReceiveDisconnectMapsToDirectConnectionUnavailable() async throws {
    let socket = RecordingWebRTCSocket(
      receiveBehavior: .fails,
      closeCode: .abnormalClosure
    )
    let client = try makeSignalingClient(socket: socket)
    try await client.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))

    do {
      _ = try await client.receive()
      XCTFail("Expected peer disconnect")
    } catch {
      XCTAssertEqual(error as? PeerTransportError, .directConnectionUnavailable)
    }
  }

  func testSignalingTicketExpiryAfterSetupMapsToDirectConnectionUnavailable() async throws {
    let socket = RecordingWebRTCSocket(
      receiveBehavior: .fails,
      closeCode: .policyViolation
    )
    let client = try makeSignalingClient(socket: socket)
    try await client.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))

    do {
      _ = try await client.receive()
      XCTFail("Expected expired-ticket closure")
    } catch {
      XCTAssertEqual(error as? PeerTransportError, .directConnectionUnavailable)
    }
  }

  func testSignalingConsumesReadyBeforeReceivingNegotiationEnvelope() async throws {
    let answer = WebRTCSignalingEnvelope(
      type: .answer,
      sdp: "v=0\r\na=fingerprint:sha-256 answer\r\na=candidate:1 1 udp 1 192.0.2.2 9 typ host\r\n"
    )
    let answerData = try JSONEncoder().encode(answer)
    let socket = RecordingWebRTCSocket(
      receiveBehavior: .fails,
      incomingMessages: [
        .string(#"{"type":"ready"}"#),
        .data(answerData)
      ]
    )
    let client = try makeSignalingClient(socket: socket)

    try await client.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))
    let received = try await client.receive()

    XCTAssertEqual(received, answer)
  }

  func testSignalingAsynchronousAuthorizationRejectionBeforeReadyIsUnauthorized() async throws {
    let socket = RecordingWebRTCSocket(
      receiveBehavior: .fails,
      closeCode: .policyViolation,
      incomingMessages: []
    )
    let client = try makeSignalingClient(socket: socket)

    do {
      try await client.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))
      XCTFail("Expected authentication rejection")
    } catch {
      XCTAssertEqual(error as? PeerTransportError, .unauthorized)
    }
  }

  func testSignalingMalformedAcknowledgementBeforeReadyIsUnauthorized() async throws {
    let socket = RecordingWebRTCSocket(
      receiveBehavior: .fails,
      incomingMessages: [.string("not-json")]
    )
    let client = try makeSignalingClient(socket: socket)

    do {
      try await client.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))
      XCTFail("Expected malformed pre-ready acknowledgement to be rejected")
    } catch {
      XCTAssertEqual(error as? PeerTransportError, .unauthorized)
    }
  }

  func testSignalingReadyDoesNotPermitASecondOutboundEnvelope() async throws {
    let socket = RecordingWebRTCSocket(receiveBehavior: .fails)
    let client = try makeSignalingClient(socket: socket)
    try await client.connect(ticket: PeerSessionTicket(serialized: "signed-ticket"))
    try await client.send(WebRTCSignalingEnvelope(type: .offer, sdp: "offer"))

    do {
      try await client.send(WebRTCSignalingEnvelope(type: .answer, sdp: "answer"))
      XCTFail("Expected the one-envelope limit to remain in force after ready")
    } catch {
      XCTAssertEqual(error as? PeerTransportError, .signalingRejected)
    }
  }

  private func makeSignalingClient(
    socket: any WebRTCWebSocketDriving,
    receiveTimeoutNanoseconds: UInt64 = 50_000_000
  ) throws -> WebRTCSignalingClient {
    try WebRTCSignalingClient(
      accountServiceURL: URL(string: "https://account.example")!,
      accessToken: "access-token",
      installationID: "installation-id",
      socket: socket,
      negotiationReceiveTimeoutNanoseconds: receiveTimeoutNanoseconds
    )
  }
}

private enum TestFailure: Error, Sendable {
  case iceFailed
  case socketFailed
}

private actor CallOrder {
  private var calls: [PeerTransportKind] = []
  func append(_ kind: PeerTransportKind) { calls.append(kind) }
  func values() -> [PeerTransportKind] { calls }
}

private final class StubPeerTransport: PeerTransporting, @unchecked Sendable {
  let kind: PeerTransportKind
  let events: AsyncStream<PeerTransportEvent>
  private let connectError: PeerTransportError?
  private let order: CallOrder

  init(kind: PeerTransportKind, connectError: PeerTransportError? = nil, order: CallOrder) {
    self.kind = kind
    self.connectError = connectError
    self.order = order
    self.events = AsyncStream<PeerTransportEvent> { _ in }
  }

  func connect(ticket: PeerSessionTicket) async throws {
    await order.append(kind)
    if let connectError { throw connectError }
  }

  func send(_ data: Data) async throws {}
  func close(reason: PeerTransportCloseReason) async {}
}

private actor RecordingLANConnection: LANConnectionDriving {
  struct Snapshot: Sendable {
    let connectCount: Int
    let security: LANTransportSecurity?
    let frames: [Data]
  }

  private var connectCount = 0
  private var security: LANTransportSecurity?
  private var frames: [Data] = []
  private let connectDelayNanoseconds: UInt64

  init(connectDelayNanoseconds: UInt64 = 0) {
    self.connectDelayNanoseconds = connectDelayNanoseconds
  }

  func connect(security: LANTransportSecurity) async throws {
    if connectDelayNanoseconds > 0 {
      try await Task.sleep(nanoseconds: connectDelayNanoseconds)
    }
    connectCount += 1
    self.security = security
  }

  func send(frame: Data) async throws { frames.append(frame) }
  func setEventHandler(_ handler: @escaping @Sendable (Result<Data, Error>) -> Void) async {}
  func close() async {}

  func snapshot() -> Snapshot {
    Snapshot(connectCount: connectCount, security: security, frames: frames)
  }
}

private actor RecordingWebRTCSignaling: WebRTCSignaling {
  private var inbound: [WebRTCSignalingEnvelope]
  private var sent: [WebRTCSignalingEnvelope] = []

  init(inbound: [WebRTCSignalingEnvelope]) { self.inbound = inbound }

  func connect(ticket: PeerSessionTicket) async throws {}
  func send(_ envelope: WebRTCSignalingEnvelope) async throws { sent.append(envelope) }
  func receive() async throws -> WebRTCSignalingEnvelope { inbound.removeFirst() }
  func close() async {}
  func sentEnvelopes() -> [WebRTCSignalingEnvelope] { sent }
}

private final class RecordingWebRTCSocket: WebRTCWebSocketDriving, @unchecked Sendable {
  enum ReceiveBehavior {
    case waitsForCancellation
    case fails
  }

  private let lock = NSLock()
  private let receiveBehavior: ReceiveBehavior
  private let configuredCloseCode: URLSessionWebSocketTask.CloseCode
  private let sendError: TestFailure?
  private var incomingMessages: [WebRTCWebSocketMessage]
  private var recordedCancelCode: URLSessionWebSocketTask.CloseCode?

  init(
    receiveBehavior: ReceiveBehavior,
    closeCode: URLSessionWebSocketTask.CloseCode = .invalid,
    incomingMessages: [WebRTCWebSocketMessage] = [.string(#"{"type":"ready"}"#)],
    sendError: TestFailure? = nil
  ) {
    self.receiveBehavior = receiveBehavior
    configuredCloseCode = closeCode
    self.incomingMessages = incomingMessages
    self.sendError = sendError
  }

  var closeCode: URLSessionWebSocketTask.CloseCode { configuredCloseCode }

  func resume() {}

  func send(_ message: WebRTCWebSocketMessage) async throws {
    if let sendError { throw sendError }
  }

  func receive() async throws -> WebRTCWebSocketMessage {
    if let message = lock.withLock({ () -> WebRTCWebSocketMessage? in
      guard !incomingMessages.isEmpty else { return nil }
      return incomingMessages.removeFirst()
    }) {
      return message
    }
    switch receiveBehavior {
    case .waitsForCancellation:
      try await Task.sleep(nanoseconds: UInt64.max)
      throw TestFailure.socketFailed
    case .fails:
      throw TestFailure.socketFailed
    }
  }

  func cancel(with closeCode: URLSessionWebSocketTask.CloseCode) {
    lock.withLock { recordedCancelCode = closeCode }
  }

  func cancelCode() -> URLSessionWebSocketTask.CloseCode? {
    lock.withLock { recordedCancelCode }
  }
}

private actor RecordingWebRTCPeerConnection: WebRTCPeerConnectionDriving {
  private var capturedConfiguration: WebRTCConnectionConfiguration?
  private var waitedForGathering = false
  private var readLocalDescriptionBeforeGathering = false
  private let openError: Error?

  private var failFirstStart: Bool
  init(openError: Error? = nil, failFirstStart: Bool = false) {
    self.openError = openError
    self.failFirstStart = failFirstStart
  }

  func start(
    configuration: WebRTCConnectionConfiguration,
    role: WebRTCPeerRole,
    eventHandler: @escaping @Sendable (Result<Data, Error>) -> Void
  ) async throws {
    if failFirstStart {
      failFirstStart = false
      throw PeerTransportError.directConnectionUnavailable
    }
    capturedConfiguration = configuration
  }

  func createOffer() async throws -> String { "v=0\r\na=fingerprint:sha-256 offer\r\n" }
  func createAnswer() async throws -> String { "v=0\r\na=fingerprint:sha-256 answer\r\n" }
  func setLocalDescription(type: WebRTCSignalingType, sdp: String) async throws {}
  func setRemoteDescription(type: WebRTCSignalingType, sdp: String) async throws {}
  func waitForICEGatheringComplete() async throws { waitedForGathering = true }

  func localDescription() async throws -> String {
    if !waitedForGathering { readLocalDescriptionBeforeGathering = true }
    return "v=0\r\na=fingerprint:sha-256 local\r\na=candidate:1 1 udp 1 192.0.2.1 9 typ host\r\n"
  }

  func waitForDataChannelOpen() async throws {
    if let openError { throw openError }
  }

  func send(_ data: Data) async throws {}
  func close() async {}

  func configuration() -> WebRTCConnectionConfiguration? { capturedConfiguration }
  func didWaitForICEGatheringBeforeReadingLocalDescription() -> Bool {
    waitedForGathering && !readLocalDescriptionBeforeGathering
  }
}
