// SPDX-License-Identifier: Apache-2.0
@preconcurrency import Foundation

public enum WebRTCPeerRole: Equatable, Sendable {
  case offerer
  case answerer
}

public enum WebRTCIceTransportPolicy: Equatable, Sendable {
  case all
}

public struct WebRTCICEServer: Equatable, Sendable {
  public let urls: [String]
  public let username: String?
  public let credential: String?

  public init(urls: [String], username: String? = nil, credential: String? = nil) {
    self.urls = urls
    self.username = username
    self.credential = credential
  }
}

public struct WebRTCDataChannelConfiguration: Equatable, Sendable {
  public let isOrdered: Bool
  public let maximumRetransmits: Int?
  public let maximumPacketLifetimeMilliseconds: Int?

  public init(
    isOrdered: Bool,
    maximumRetransmits: Int?,
    maximumPacketLifetimeMilliseconds: Int?
  ) {
    self.isOrdered = isOrdered
    self.maximumRetransmits = maximumRetransmits
    self.maximumPacketLifetimeMilliseconds = maximumPacketLifetimeMilliseconds
  }
}

public struct WebRTCConnectionConfiguration: Equatable, Sendable {
  public let iceServers: [WebRTCICEServer]
  public let iceTransportPolicy: WebRTCIceTransportPolicy
  public let usesDTLS: Bool
  public let trickleICE: Bool
  public let dataChannel: WebRTCDataChannelConfiguration

  public static let stunOnly = Self(
    iceServers: [
      WebRTCICEServer(urls: ["stun:stun.cloudflare.com:3478"]),
      WebRTCICEServer(urls: ["stun:stun.l.google.com:19302"])
    ],
    iceTransportPolicy: .all,
    usesDTLS: true,
    trickleICE: false,
    dataChannel: WebRTCDataChannelConfiguration(
      isOrdered: true,
      maximumRetransmits: nil,
      maximumPacketLifetimeMilliseconds: nil
    )
  )

  public init(
    iceServers: [WebRTCICEServer],
    iceTransportPolicy: WebRTCIceTransportPolicy,
    usesDTLS: Bool,
    trickleICE: Bool,
    dataChannel: WebRTCDataChannelConfiguration
  ) {
    self.iceServers = iceServers
    self.iceTransportPolicy = iceTransportPolicy
    self.usesDTLS = usesDTLS
    self.trickleICE = trickleICE
    self.dataChannel = dataChannel
  }

  fileprivate func validate() throws {
    guard !iceServers.isEmpty,
          iceServers.allSatisfy({ server in
            !server.urls.isEmpty
              && server.urls.allSatisfy { $0.lowercased().hasPrefix("stun:") }
              && server.username == nil
              && server.credential == nil
          }),
          iceTransportPolicy == .all,
          usesDTLS,
          !trickleICE,
          dataChannel.isOrdered,
          dataChannel.maximumRetransmits == nil,
          dataChannel.maximumPacketLifetimeMilliseconds == nil else {
      throw PeerTransportError.invalidConfiguration
    }
  }
}

struct WebRTCIncomingDataChannelDescriptor: Equatable, Sendable {
  static let required = Self(
    label: "clipray-rpc-v1",
    protocolName: "clipray-peer-v1",
    isOrdered: true,
    isReliable: true,
    maximumRetransmits: nil,
    maximumPacketLifetimeMilliseconds: nil,
    isNegotiated: false
  )

  let label: String
  let protocolName: String
  let isOrdered: Bool
  let isReliable: Bool
  let maximumRetransmits: Int?
  let maximumPacketLifetimeMilliseconds: Int?
  let isNegotiated: Bool
}

struct WebRTCDataChannelGate {
  enum Admission: Equatable {
    case accepted
    case invalid
    case additional
  }

  private var acceptedIdentifier: ObjectIdentifier?

  mutating func admit(
    _ identifier: ObjectIdentifier,
    descriptor: WebRTCIncomingDataChannelDescriptor
  ) -> Admission {
    guard acceptedIdentifier == nil else { return .additional }
    guard descriptor == .required else { return .invalid }
    acceptedIdentifier = identifier
    return .accepted
  }

  func accepts(_ identifier: ObjectIdentifier) -> Bool {
    acceptedIdentifier == identifier
  }
}

protocol WebRTCPeerConnectionDriving: Sendable {
  func start(
    configuration: WebRTCConnectionConfiguration,
    role: WebRTCPeerRole,
    eventHandler: @escaping @Sendable (Result<Data, Error>) -> Void
  ) async throws
  func createOffer() async throws -> String
  func createAnswer() async throws -> String
  func setLocalDescription(type: WebRTCSignalingType, sdp: String) async throws
  func setRemoteDescription(type: WebRTCSignalingType, sdp: String) async throws
  func waitForICEGatheringComplete() async throws
  func localDescription() async throws -> String
  func waitForDataChannelOpen() async throws
  func send(_ data: Data) async throws
  func close() async
}

/// One DTLS-protected, ordered, reliable DataChannel negotiated by a single
/// bundled offer/answer pair. This type has no API capable of sending an RPC
/// envelope to the rendezvous service.
public actor WebRTCPeerTransport: PeerTransporting {
  public nonisolated let kind: PeerTransportKind = .webRTC
  public nonisolated let events: AsyncStream<PeerTransportEvent>

  private let eventContinuation: AsyncStream<PeerTransportEvent>.Continuation
  private let role: WebRTCPeerRole
  private let peerConnection: any WebRTCPeerConnectionDriving
  private let signaling: any WebRTCSignaling
  private let configuration: WebRTCConnectionConfiguration
  private var connected = false
  private var reverse: ReverseTCPTransport?
  private var closed = false

  init(
    role: WebRTCPeerRole,
    peerConnection: any WebRTCPeerConnectionDriving,
    signaling: any WebRTCSignaling,
    configuration: WebRTCConnectionConfiguration = .stunOnly
  ) {
    let stream = AsyncStream<PeerTransportEvent>.makeStream()
    events = stream.stream
    eventContinuation = stream.continuation
    self.role = role
    self.peerConnection = peerConnection
    self.signaling = signaling
    self.configuration = configuration
  }

  public func connect(ticket: PeerSessionTicket) async throws {
    _ = try await negotiate(ticket: ticket, allowTCP: false)
  }

  package func negotiate(ticket: PeerSessionTicket, allowTCP: Bool) async throws -> any PeerTransporting {
    guard !closed else { throw PeerTransportError.notConnected }
    guard !connected else { throw PeerTransportError.notConnected }
    guard !ticket.serialized.isEmpty else { throw PeerTransportError.unauthorized }

    do {
      try configuration.validate()
      let continuation = eventContinuation
      let handler: @Sendable (Result<Data, Error>) -> Void = { result in
        switch result {
        case let .success(data): continuation.yield(.data(data))
        case .failure: continuation.yield(.closed(.transportFailure))
        }
      }
      do {
        try await peerConnection.start(configuration: configuration, role: role, eventHandler: handler)
      } catch PeerTransportError.directConnectionUnavailable where role == .answerer {
        NSLog("ClipRay native answerer startup retry")
        try await Task.sleep(nanoseconds: 250_000_000)
        guard !closed else { throw PeerTransportError.notConnected }
        try await peerConnection.start(configuration: configuration, role: role, eventHandler: handler)
      }
      try Task.checkCancellation()
      try await signaling.connect(ticket: ticket)

      switch role {
      case .offerer:
        let offer = try await peerConnection.createOffer()
        try await peerConnection.setLocalDescription(type: .offer, sdp: offer)
        try await peerConnection.waitForICEGatheringComplete()
        let bundledOffer = try scopedSDP(await peerConnection.localDescription())
        try validateBundledSDP(bundledOffer)
        try await signaling.send(WebRTCSignalingEnvelope(type: .offer, sdp: bundledOffer))
        let answer = try await signaling.receive()
        guard answer.type == .answer else { throw PeerTransportError.signalingRejected }
        try validateBundledSDP(answer.sdp)
        try await peerConnection.setRemoteDescription(type: .answer, sdp: scopedSDP(answer.sdp))
      case .answerer:
        let offer = try await signaling.receive()
        guard offer.type == .offer else { throw PeerTransportError.signalingRejected }
        if allowTCP, offer == ReverseTCPTransport.offer {
          guard !closed, let tcp = ReverseTCPTransport.configured(listener: false) else {
            throw PeerTransportError.directConnectionUnavailable
          }
          reverse = tcp
          await peerConnection.close()
          try Task.checkCancellation()
          try await tcp.connect(ticket: ticket)
          await signaling.close()
          guard !closed else { throw CancellationError() }
          return tcp
        }
        try validateBundledSDP(offer.sdp)
        try await peerConnection.setRemoteDescription(type: .offer, sdp: scopedSDP(offer.sdp))
        let answer = try await peerConnection.createAnswer()
        try await peerConnection.setLocalDescription(type: .answer, sdp: answer)
        try await peerConnection.waitForICEGatheringComplete()
        let bundledAnswer = try scopedSDP(await peerConnection.localDescription())
        try validateBundledSDP(bundledAnswer)
        try await signaling.send(WebRTCSignalingEnvelope(type: .answer, sdp: bundledAnswer))
      }

      try await peerConnection.waitForDataChannelOpen()
      connected = true
      await signaling.close()
      return self
    } catch {
      await reverse?.close(reason: .transportFailure)
      await signaling.close()
      await peerConnection.close()
      if (error as? URLError)?.code == .timedOut { throw error }
      if let transportError = error as? PeerTransportError { throw transportError }
      throw PeerTransportError.directConnectionUnavailable
    }
  }

  public func send(_ data: Data) async throws {
    guard connected, !closed else { throw PeerTransportError.notConnected }
    guard data.count <= PeerRPCEnvelope.maximumFrameBytes else {
      throw PeerTransportError.frameTooLarge
    }
    do {
      try await peerConnection.send(data)
    } catch let error as PeerTransportError {
      throw error
    } catch {
      throw PeerTransportError.directConnectionUnavailable
    }
  }

  public func close(reason: PeerTransportCloseReason) async {
    guard !closed else { return }
    closed = true
    connected = false
    await reverse?.close(reason: reason)
    await signaling.close()
    await peerConnection.close()
    eventContinuation.yield(.closed(reason))
    eventContinuation.finish()
  }

  public nonisolated static let publicOnly = ProcessInfo.processInfo.arguments.contains("--public-ice-only")


  private func scopedSDP(_ sdp: String) throws -> String {
    try Self.publicOnly ? Self.publicSDP(sdp) : sdp
  }

  // Optional IPv4 WAN diagnostics; never substitute host or TURN candidates.
  static func canPublishEarly(_ sdp: String?, publicMode: Bool) -> Bool {
    guard publicMode, let sdp else { return false }
    return (try? publicSDP(sdp)) != nil
  }

  static func publicSDP(_ sdp: String) throws -> String {
    var found = false
    let lines = sdp.components(separatedBy: "\r\n").filter { line in
      guard line.lowercased().hasPrefix("a=candidate:") else { return true }
      let parts = line.split(separator: " ")
      guard parts.count >= 8, parts[2].lowercased() == "udp", parts[7] == "srflx" else { return false }
      let ip = parts[4].split(separator: ".", omittingEmptySubsequences: false)
      let bytes = ip.compactMap { UInt8($0) }
      guard ip.count == 4, bytes.count == 4 else { return false }
      switch (bytes[0], bytes[1], bytes[2]) {
      case (0, _, _), (10, _, _), (100, 64...127, _), (127, _, _), (169, 254, _),
           (172, 16...31, _), (192, 168, _), (192, 0, 0), (192, 0, 2), (198, 18...19, _),
           (198, 51, 100), (203, 0, 113), (224..., _, _): return false
      default: found = true; return true
      }
    }
    guard found else { throw PeerTransportError.directConnectionUnavailable }
    return lines.joined(separator: "\r\n")
  }

  private func validateBundledSDP(_ sdp: String) throws {
    let lines = sdp.split(whereSeparator: \Character.isNewline)
    let hasRelayCandidate = lines.contains { line in
      let fields = line
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
        .split(whereSeparator: \Character.isWhitespace)
      guard fields.first?.hasPrefix("a=candidate:") == true else { return false }
      return fields.indices.dropLast().contains { index in
        fields[index] == "typ" && fields[fields.index(after: index)] == "relay"
      }
    }

    guard sdp.range(of: "a=fingerprint:", options: [.caseInsensitive]) != nil,
          sdp.range(of: "a=candidate:", options: [.caseInsensitive]) != nil,
          !hasRelayCandidate else {
      throw PeerTransportError.directConnectionUnavailable
    }
  }
}
