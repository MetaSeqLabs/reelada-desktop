// SPDX-License-Identifier: Apache-2.0
import Foundation
@preconcurrency import Network
import CryptoKit
import Security

struct TCPFrames {
  private var buffer = Data()

  mutating func feed(_ bytes: Data) throws -> [Data] {
    buffer.append(bytes)
    var frames: [Data] = []
    while buffer.count >= 4 {
      let size = buffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
      guard size > 0, size <= PeerRPCEnvelope.maximumFrameBytes else {
        throw PeerTransportError.frameTooLarge
      }
      guard buffer.count >= size + 4 else { break }
      frames.append(Data(buffer.dropFirst(4).prefix(size)))
      buffer.removeFirst(4 + size)
    }
    return frames
  }
}

/// Reverse dial only to the locally provisioned endpoint. The invitation cannot
/// supply an address, credentials or an alternative certificate.
public final class ReverseTCPTransport: PeerTransporting, @unchecked Sendable {
  public let kind: PeerTransportKind = .tcp
  public let events: AsyncStream<PeerTransportEvent>
  private let sink: AsyncStream<PeerTransportEvent>.Continuation
  // All mutable state below is confined to queue, including Network callbacks.
  private let queue = DispatchQueue(label: "Reelada.reverseTCP")
  private let parameters: NWParameters
  private let endpoint: NWEndpoint
  private let server: Bool
  private var listener: NWListener?
  private var socket: NWConnection?
  private var frames = TCPFrames()
  private var pending: OneShotContinuation<Void>?
  private var proof = Data()
  private var ready = false
  private var closed = false
  private var onListening: (@Sendable (UInt16) -> Void)?
  package static let offer = WebRTCSignalingEnvelope(type: .offer, sdp: "a=reelada-reverse-tls:1")

  public static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/ReeladaCommunity/DirectTCP")

  public static func configured(listener: Bool, directory: URL = defaultDirectory) -> ReverseTCPTransport? {
    guard let host = try? String(contentsOf: directory.appendingPathComponent("endpoint"), encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines), IPv4Address(host) != nil else { return nil }
    return try? ReverseTCPTransport(listener: listener, directory: directory, host: host, port: 54187)
  }

  init(listener: Bool, directory: URL, host: String, port: UInt16) throws {
    let pair = AsyncStream<PeerTransportEvent>.makeStream(bufferingPolicy: .bufferingOldest(128))
    events = pair.stream
    sink = pair.continuation
    server = listener
    func read(_ name: String) throws -> Data { try Data(contentsOf: directory.appendingPathComponent(name)) }
    let pin = try read("peer.der")
    let attrs: [CFString:Any] = [kSecAttrKeyType:kSecAttrKeyTypeRSA, kSecAttrKeyClass:kSecAttrKeyClassPrivate]
    guard let key = SecKeyCreateWithData(try read("key.der") as CFData, attrs as CFDictionary, nil),
          let cert = SecCertificateCreateWithData(nil, try read("cert.der") as CFData),
          let identity = SecIdentityCreate(nil, cert, key),
          let local = sec_identity_create(identity),
          SecCertificateCreateWithData(nil, pin as CFData) != nil,
          let number = NWEndpoint.Port(rawValue: port),
          port != 0 || (listener && host == "127.0.0.1") else {
      throw PeerTransportError.invalidConfiguration
    }
    endpoint = .hostPort(host: NWEndpoint.Host(host), port: number)
    let tls = NWProtocolTLS.Options()
    let options = tls.securityProtocolOptions
    sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
    sec_protocol_options_set_local_identity(options, local)
    sec_protocol_options_set_peer_authentication_required(options, true)
    sec_protocol_options_set_verify_block(options, { _, trust, complete in
      let ref = sec_trust_copy_ref(trust).takeRetainedValue()
      guard let leaf = (SecTrustCopyCertificateChain(ref) as? [SecCertificate])?.first,
            SecCertificateCopyData(leaf) as Data == pin else { complete(false); return }
      SecTrustSetAnchorCertificates(ref, [leaf] as CFArray)
      SecTrustSetAnchorCertificatesOnly(ref, true)
      SecTrustSetNetworkFetchAllowed(ref, false)
      SecTrustSetPolicies(ref, SecPolicyCreateBasicX509())
      complete(SecTrustEvaluateWithError(ref, nil))
    }, queue)
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.enableKeepalive = true
    parameters = NWParameters(tls: tls, tcp: tcp)
    parameters.allowLocalEndpointReuse = true
    if listener { parameters.requiredLocalEndpoint = endpoint }
  }

  public func connect(ticket: PeerSessionTicket) async throws {
    try await connect(ticket: ticket, listening: nil)
  }

  package func connect(ticket: PeerSessionTicket, listening: (@Sendable (UInt16) -> Void)?) async throws {
    guard !ticket.serialized.isEmpty else { throw PeerTransportError.unauthorized }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
        queue.async { [self] in
          guard !closed, !ready, pending == nil else { c.resume(throwing: PeerTransportError.notConnected); return }
          pending = OneShotContinuation(c)
          onListening = listening
          proof = Data(SHA256.hash(data: Data(ticket.serialized.utf8)))
          queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            if self?.pending != nil { self?.stop() }
          }
          if server {
            do {
              let inbound = try NWListener(using: parameters)
              listener = inbound
              inbound.stateUpdateHandler = { [weak self] state in
                guard let self, !self.closed, let active = self.listener else { return }
                switch state {
                case .ready:
                  guard let port = active.port?.rawValue, port != 0 else { self.stop(); return }
                  self.onListening?(port)
                  self.onListening = nil
                case .failed(let error): self.failListener(error)
                case .waiting(.posix(.EADDRINUSE)): self.stop(error: POSIXError(.EADDRINUSE))
                default: break
                }
              }
              inbound.newConnectionHandler = { [weak self] connection in
                guard let self, !self.closed, self.socket == nil else { connection.cancel(); return }
                self.start(connection)
              }
              inbound.start(queue: queue)
            } catch { failListener(error) }
          } else { start(NWConnection(to: endpoint, using: parameters)) }
        }
      }
    } onCancel: { self.queue.async { self.stop() } }
  }

  private func failListener(_ error: Error) {
    if case .posix(.EADDRINUSE)? = error as? NWError {
      stop(error: POSIXError(.EADDRINUSE))
    } else {
      stop()
    }
  }

  private func start(_ link: NWConnection) {
    socket = link
    link.stateUpdateHandler = { [weak self] state in
      guard let self, !self.closed else { return }
      switch state {
      case .ready:
        self.write(self.proof, result: nil)
        self.receive()
      case .failed(let error):
        if case .tls = error { self.stop(error: PeerTransportError.unauthorized) } else { self.stop() }
      case .cancelled: self.stop()
      default: break
      }
    }
    link.start(queue: queue)
  }

  private func receive() {
    socket?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
      guard let self, !self.closed else { return }
      do {
        if let data {
          for frame in try self.frames.feed(data) {
            if !self.ready {
              guard frame == self.proof else { self.stop(error: PeerTransportError.unauthorized); return }
              self.ready = true
              self.listener?.cancel()
              self.listener = nil
              self.pending?.resume(returning: ())
              self.pending = nil
            } else if case .dropped = self.sink.yield(.data(frame)) { self.stop(); return }
          }
        }
        if done || error != nil { self.stop() } else { self.receive() }
      } catch { self.stop(error: PeerTransportError.invalidFrame) }
    }
  }

  public func send(_ data: Data) async throws {
    guard !data.isEmpty, data.count <= PeerRPCEnvelope.maximumFrameBytes else {
      throw PeerTransportError.frameTooLarge
    }
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void,Error>) in
      queue.async { [self] in
        guard ready, !closed else { c.resume(throwing: PeerTransportError.notConnected); return }
        write(data, result: OneShotContinuation(c))
      }
    }
  }

  private func write(_ payload: Data, result: OneShotContinuation<Void>?) {
    var data = withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Data($0) }
    data.append(payload)
    socket?.send(content: data, completion: .contentProcessed { [weak self] error in
      if let error {
        result?.resume(throwing: error)
        self?.stop()
      } else { result?.resume(returning: ()) }
    })
  }

  public func close(reason: PeerTransportCloseReason) async {
    await withCheckedContinuation { c in
      queue.async { [self] in stop(reason); c.resume() }
    }
  }

  private func stop(_ reason: PeerTransportCloseReason = .transportFailure,
                    error: Error = PeerTransportError.directConnectionUnavailable) {
    guard !closed else { return }
    closed = true
    onListening = nil
    listener?.cancel()
    socket?.cancel()
    pending?.resume(throwing: error)
    pending = nil
    sink.yield(.closed(reason))
    sink.finish()
  }
}
