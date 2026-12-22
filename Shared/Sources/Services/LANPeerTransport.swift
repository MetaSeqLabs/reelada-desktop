// SPDX-License-Identifier: Apache-2.0
@preconcurrency import Foundation
@preconcurrency import Network
import Security

enum LANTransportSecurity: Equatable, Sendable {
  case tls13
}

enum LANPeerFrame: Equatable, Sendable {
  case ticket(PeerSessionTicket)
  case payload(Data)

  private enum Kind: String, Codable { case ticket, payload }
  private struct WireValue: Codable {
    let type: Kind
    let ticket: String?
    let payload: Data?
  }

  func encodedData() throws -> Data {
    let value: WireValue
    switch self {
    case let .ticket(ticket):
      value = WireValue(type: .ticket, ticket: ticket.serialized, payload: nil)
    case let .payload(payload):
      guard payload.count <= PeerRPCEnvelope.maximumFrameBytes else {
        throw PeerTransportError.frameTooLarge
      }
      value = WireValue(type: .payload, ticket: nil, payload: payload)
    }
    let data = try JSONEncoder().encode(value)
    guard data.count <= NetworkLANConnection.maximumWireFrameBytes else {
      throw PeerTransportError.frameTooLarge
    }
    return data
  }

  static func decode(_ data: Data) throws -> Self {
    guard data.count <= NetworkLANConnection.maximumWireFrameBytes,
          let value = try? JSONDecoder().decode(WireValue.self, from: data) else {
      throw PeerTransportError.invalidFrame
    }
    switch value.type {
    case .ticket:
      guard let ticket = value.ticket, !ticket.isEmpty, value.payload == nil else {
        throw PeerTransportError.invalidFrame
      }
      return .ticket(PeerSessionTicket(serialized: ticket))
    case .payload:
      guard value.ticket == nil, let payload = value.payload,
            payload.count <= PeerRPCEnvelope.maximumFrameBytes else {
        throw PeerTransportError.invalidFrame
      }
      return .payload(payload)
    }
  }
}

protocol LANConnectionDriving: Sendable {
  func connect(security: LANTransportSecurity) async throws
  func send(frame: Data) async throws
  func setEventHandler(_ handler: @escaping @Sendable (Result<Data, Error>) -> Void) async
  func close() async
}

/// Client-side Bonjour transport. The Node listener is introduced by the peer
/// session host, while both sides share the same length-bounded wire frames.
public actor LANPeerTransport: PeerTransporting {
  public nonisolated let kind: PeerTransportKind = .lan
  public nonisolated let events: AsyncStream<PeerTransportEvent>

  private let eventContinuation: AsyncStream<PeerTransportEvent>.Continuation
  private let connection: any LANConnectionDriving
  private let connectionTimeoutNanoseconds: UInt64
  private var connected = false
  private var closed = false

  public init(
    bonjourServiceName: String,
    domain: String = "local.",
    serverName: String? = nil
  ) {
    let stream = AsyncStream<PeerTransportEvent>.makeStream()
    events = stream.stream
    eventContinuation = stream.continuation
    connection = NetworkLANConnection(
      endpoint: .service(
        name: bonjourServiceName,
        type: "_clipray-node._tcp",
        domain: domain,
        interface: nil
      ),
      serverName: serverName
    )
    connectionTimeoutNanoseconds = 3_000_000_000
  }

  /// Uses an already-resolved Bonjour host and port. This avoids a second
  /// service-name resolution race during the first connection attempt.
  public init(host: String, port: UInt16, serverName: String? = nil) {
    let stream = AsyncStream<PeerTransportEvent>.makeStream()
    events = stream.stream
    eventContinuation = stream.continuation
    connection = NetworkLANConnection(
      endpoint: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!),
      serverName: serverName
    )
    connectionTimeoutNanoseconds = 3_000_000_000
  }

  init(
    connection: any LANConnectionDriving,
    connectionTimeoutNanoseconds: UInt64 = 3_000_000_000
  ) {
    let stream = AsyncStream<PeerTransportEvent>.makeStream()
    events = stream.stream
    eventContinuation = stream.continuation
    self.connection = connection
    self.connectionTimeoutNanoseconds = connectionTimeoutNanoseconds
  }

  public func connect(ticket: PeerSessionTicket) async throws {
    guard !closed else { throw PeerTransportError.notConnected }
    guard !ticket.serialized.isEmpty else { throw PeerTransportError.unauthorized }
    guard !connected else { return }

    let continuation = eventContinuation
    await connection.setEventHandler { result in
      switch result {
      case let .success(data):
        guard let frame = try? LANPeerFrame.decode(data), case let .payload(payload) = frame else {
          continuation.yield(.closed(.transportFailure))
          return
        }
        continuation.yield(.data(payload))
      case .failure:
        continuation.yield(.closed(.transportFailure))
      }
    }

    do {
      let connection = self.connection
      try await withPeerTransportTimeout(nanoseconds: connectionTimeoutNanoseconds) {
        try await connection.connect(security: .tls13)
      }
      try await connection.send(frame: LANPeerFrame.ticket(ticket).encodedData())
      connected = true
    } catch let error as PeerTransportError {
      await connection.close()
      throw error
    } catch {
      await connection.close()
      throw PeerTransportError.directConnectionUnavailable
    }
  }

  public func send(_ data: Data) async throws {
    guard connected, !closed else { throw PeerTransportError.notConnected }
    do {
      try await connection.send(frame: LANPeerFrame.payload(data).encodedData())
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
    await connection.close()
    eventContinuation.yield(.closed(reason))
    eventContinuation.finish()
  }
}

final class NetworkLANConnection: LANConnectionDriving, @unchecked Sendable {
  static let maximumWireFrameBytes = PeerRPCEnvelope.maximumFrameBytes + 8 * 1024

  private let endpoint: NWEndpoint
  private let serverName: String?
  private let queue = DispatchQueue(label: "com.clipray.peer.lan")
  private let lock = NSLock()
  private var connection: NWConnection?
  private var eventHandler: (@Sendable (Result<Data, Error>) -> Void)?
  private var receiveBuffer = Data()

  init(endpoint: NWEndpoint, serverName: String?) {
    self.endpoint = endpoint
    self.serverName = serverName
  }

  func setEventHandler(_ handler: @escaping @Sendable (Result<Data, Error>) -> Void) async {
    lock.withLock { eventHandler = handler }
  }

  func connect(security: LANTransportSecurity) async throws {
    guard security == .tls13 else { throw PeerTransportError.invalidConfiguration }
    let tls = NWProtocolTLS.Options()
    sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
    sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "clipray-peer/1")
    if let serverName {
      sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, serverName)
    }
    sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
      let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
      complete(SecTrustEvaluateWithError(secTrust, nil))
    }, queue)

    let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    parameters.prohibitExpensivePaths = false
    let connection = NWConnection(to: endpoint, using: parameters)
    lock.withLock { self.connection = connection }

    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      let resume = OneShotContinuation(continuation)
      connection.stateUpdateHandler = { [weak self] state in
        switch state {
        case .ready:
          resume.resume(returning: ())
          self?.receiveNext()
        case let .failed(error):
          resume.resume(throwing: error)
          self?.emit(.failure(error))
        case .cancelled:
          resume.resume(throwing: PeerTransportError.directConnectionUnavailable)
        default:
          break
        }
      }
      connection.start(queue: queue)
    }
  }

  func send(frame: Data) async throws {
    guard frame.count <= Self.maximumWireFrameBytes else { throw PeerTransportError.frameTooLarge }
    guard let connection = lock.withLock({ connection }) else { throw PeerTransportError.notConnected }
    var length = UInt32(frame.count).bigEndian
    var packet = withUnsafeBytes(of: &length) { Data($0) }
    packet.append(frame)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      connection.send(content: packet, completion: .contentProcessed { error in
        if let error { continuation.resume(throwing: error) }
        else { continuation.resume() }
      })
    }
  }

  func close() async {
    let connection = lock.withLock { () -> NWConnection? in
      defer { self.connection = nil }
      return self.connection
    }
    connection?.cancel()
  }

  private func receiveNext() {
    guard let connection = lock.withLock({ connection }) else { return }
    connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
      guard let self else { return }
      if let data, !data.isEmpty { self.consume(data) }
      if let error {
        self.emit(.failure(error))
        return
      }
      if isComplete {
        self.emit(.failure(PeerTransportError.directConnectionUnavailable))
        return
      }
      self.receiveNext()
    }
  }

  private func consume(_ data: Data) {
    let result: Result<[Data], Error> = lock.withLock {
      receiveBuffer.append(data)
      var frames: [Data] = []
      while receiveBuffer.count >= 4 {
        let length = receiveBuffer.prefix(4).reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
        guard length <= Self.maximumWireFrameBytes else {
          receiveBuffer.removeAll(keepingCapacity: false)
          return .failure(PeerTransportError.frameTooLarge)
        }
        let totalLength = 4 + Int(length)
        guard receiveBuffer.count >= totalLength else { break }
        frames.append(receiveBuffer.subdata(in: 4..<totalLength))
        receiveBuffer.removeSubrange(0..<totalLength)
      }
      return .success(frames)
    }
    switch result {
    case let .success(frames): frames.forEach { emit(.success($0)) }
    case let .failure(error): emit(.failure(error))
    }
  }

  private func emit(_ event: Result<Data, Error>) {
    lock.withLock { eventHandler }?(event)
  }
}

final class OneShotContinuation<Value: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Value, Error>?

  init(_ continuation: CheckedContinuation<Value, Error>) {
    self.continuation = continuation
  }

  @discardableResult
  func resume(returning value: sending Value) -> Bool {
    guard let continuation = lock.withLock({ () -> CheckedContinuation<Value, Error>? in
      defer { self.continuation = nil }
      return self.continuation
    }) else { return false }
    continuation.resume(returning: value)
    return true
  }

  @discardableResult
  func resume(throwing error: Error) -> Bool {
    guard let continuation = lock.withLock({ () -> CheckedContinuation<Value, Error>? in
      defer { self.continuation = nil }
      return self.continuation
    }) else { return false }
    continuation.resume(throwing: error)
    return true
  }
}

private func withPeerTransportTimeout<Value: Sendable>(
  nanoseconds: UInt64,
  operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
  try await withCheckedThrowingContinuation { continuation in
    let result = OneShotContinuation(continuation)
    let operationTask = Task {
      do { result.resume(returning: try await operation()) }
      catch { result.resume(throwing: error) }
    }
    Task {
      try? await Task.sleep(nanoseconds: nanoseconds)
      if result.resume(throwing: PeerTransportError.directConnectionUnavailable) {
        operationTask.cancel()
      }
    }
  }
}
