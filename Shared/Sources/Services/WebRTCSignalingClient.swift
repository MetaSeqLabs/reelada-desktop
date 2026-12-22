// SPDX-License-Identifier: Apache-2.0
@preconcurrency import Foundation

public enum WebRTCSignalingType: String, Codable, Equatable, Sendable {
  case offer
  case answer

  public var isNegotiationOnly: Bool { true }
}

/// The only application-defined value the account service can forward for WebRTC. ICE
/// candidates live inside the final SDP after gathering completes; there is no
/// candidate message type and no generic payload field.
public struct WebRTCSignalingEnvelope: Codable, Equatable, Sendable {
  public let type: WebRTCSignalingType
  public let sdp: String

  private struct OpaqueDescription: Codable {
    let sdp: String
  }
  private enum CodingKeys: String, CodingKey { case type, opaque }

  public init(type: WebRTCSignalingType, sdp: String) {
    self.type = type
    self.sdp = sdp
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    type = try container.decode(WebRTCSignalingType.self, forKey: .type)
    sdp = try container.decode(OpaqueDescription.self, forKey: .opaque).sdp
    guard !sdp.isEmpty, sdp.utf8.count <= PeerRPCEnvelope.maximumFrameBytes else {
      throw PeerTransportError.invalidFrame
    }
  }

  public func encode(to encoder: Encoder) throws {
    guard !sdp.isEmpty, sdp.utf8.count <= PeerRPCEnvelope.maximumFrameBytes else {
      throw PeerTransportError.frameTooLarge
    }
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(type, forKey: .type)
    try container.encode(OpaqueDescription(sdp: sdp), forKey: .opaque)
  }
}

protocol WebRTCSignaling: Sendable {
  func connect(ticket: PeerSessionTicket) async throws
  func send(_ envelope: WebRTCSignalingEnvelope) async throws
  func receive() async throws -> WebRTCSignalingEnvelope
  func close() async
}

enum WebRTCWebSocketMessage: Sendable {
  case string(String)
  case data(Data)
}

protocol WebRTCWebSocketDriving: Sendable {
  var closeCode: URLSessionWebSocketTask.CloseCode { get }
  func resume()
  func send(_ message: WebRTCWebSocketMessage) async throws
  func receive() async throws -> WebRTCWebSocketMessage
  func cancel(with closeCode: URLSessionWebSocketTask.CloseCode)
}

private final class URLSessionWebSocketDriver: WebRTCWebSocketDriving, @unchecked Sendable {
  private let task: URLSessionWebSocketTask

  init(task: URLSessionWebSocketTask) {
    self.task = task
  }

  var closeCode: URLSessionWebSocketTask.CloseCode { task.closeCode }

  func resume() {
    task.resume()
  }

  func send(_ message: WebRTCWebSocketMessage) async throws {
    switch message {
    case let .string(text): try await task.send(.string(text))
    case let .data(data): try await task.send(.data(data))
    }
  }

  func receive() async throws -> WebRTCWebSocketMessage {
    switch try await task.receive() {
    case let .string(text): return .string(text)
    case let .data(data): return .data(data)
    @unknown default: throw PeerTransportError.invalidFrame
    }
  }

  func cancel(with closeCode: URLSessionWebSocketTask.CloseCode) {
    task.cancel(with: closeCode, reason: nil)
  }
}

/// Authenticated one-envelope-per-endpoint signaling client. Account access
/// credentials authorize the WebSocket handshake only and are never included
/// in the opaque offer/answer body.
public actor WebRTCSignalingClient: WebRTCSignaling {
  private struct Hello: Encodable {
    let ticket: String
    let installationID: String
    enum CodingKeys: String, CodingKey {
      case ticket
      case installationID = "installation_id"
    }
  }

  private let rendezvousURL: URL
  private let accessToken: String
  private let installationID: String
  private let session: URLSession
  private let injectedSocket: (any WebRTCWebSocketDriving)?
  private let negotiationReceiveTimeoutNanoseconds: UInt64
  private var socket: (any WebRTCWebSocketDriving)?
  private var sentEnvelope = false

  public init(
    accountServiceURL: URL,
    accessToken: String,
    installationID: String,
    session: URLSession? = nil
  ) throws {
    guard !accessToken.isEmpty, !installationID.isEmpty else {
      throw PeerTransportError.invalidConfiguration
    }
    rendezvousURL = try Self.makeRendezvousURL(accountServiceURL)
    self.accessToken = accessToken
    self.installationID = installationID
    self.session = session ?? URLSession(configuration: .ephemeral)
    injectedSocket = nil
    negotiationReceiveTimeoutNanoseconds = 20_000_000_000
  }

  init(
    accountServiceURL: URL,
    accessToken: String,
    installationID: String,
    socket: any WebRTCWebSocketDriving,
    negotiationReceiveTimeoutNanoseconds: UInt64
  ) throws {
    guard !accessToken.isEmpty, !installationID.isEmpty,
          negotiationReceiveTimeoutNanoseconds > 0 else {
      throw PeerTransportError.invalidConfiguration
    }
    rendezvousURL = try Self.makeRendezvousURL(accountServiceURL)
    self.accessToken = accessToken
    self.installationID = installationID
    session = URLSession(configuration: .ephemeral)
    injectedSocket = socket
    self.negotiationReceiveTimeoutNanoseconds = negotiationReceiveTimeoutNanoseconds
  }

  public func connect(ticket: PeerSessionTicket) async throws {
    guard socket == nil, !ticket.serialized.isEmpty else {
      throw PeerTransportError.invalidConfiguration
    }
    var request = URLRequest(url: rendezvousURL)
    request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
    request.timeoutInterval = 20
    let socket = injectedSocket
      ?? URLSessionWebSocketDriver(task: session.webSocketTask(with: request))
    self.socket = socket
    socket.resume()
    do {
      let hello = try JSONEncoder().encode(Hello(ticket: ticket.serialized, installationID: installationID))
      guard let text = String(data: hello, encoding: .utf8) else {
        throw PeerTransportError.invalidFrame
      }
      try await socket.send(.string(text))
      let ready = try await withWebRTCSignalingTimeout(
        nanoseconds: negotiationReceiveTimeoutNanoseconds
      ) {
        try await socket.receive()
      }
      guard isPayloadFreeReady(ready) else {
        throw PeerTransportError.unauthorized
      }
    } catch {
      let mappedError = mapped(error, socket: socket, phase: .authentication)
      self.socket = nil
      socket.cancel(with: .goingAway)
      throw mappedError
    }
  }

  public func send(_ envelope: WebRTCSignalingEnvelope) async throws {
    guard let socket else { throw PeerTransportError.notConnected }
    guard !sentEnvelope else { throw PeerTransportError.signalingRejected }
    do {
      let data = try JSONEncoder().encode(envelope)
      guard data.count <= PeerRPCEnvelope.maximumFrameBytes,
            let text = String(data: data, encoding: .utf8) else {
        throw PeerTransportError.frameTooLarge
      }
      try await socket.send(.string(text))
      sentEnvelope = true
    } catch {
      throw mapped(error, socket: socket, phase: .negotiation)
    }
  }

  public func receive() async throws -> WebRTCSignalingEnvelope {
    guard let socket else { throw PeerTransportError.notConnected }
    do {
      let message = try await withWebRTCSignalingTimeout(
        nanoseconds: negotiationReceiveTimeoutNanoseconds
      ) {
        try await socket.receive()
      }
      let data: Data
      switch message {
      case let .string(text): data = Data(text.utf8)
      case let .data(value): data = value
      }
      guard data.count <= PeerRPCEnvelope.maximumFrameBytes else {
        throw PeerTransportError.frameTooLarge
      }
      return try JSONDecoder().decode(WebRTCSignalingEnvelope.self, from: data)
    } catch {
      let mappedError = mapped(error, socket: socket, phase: .negotiation)
      socket.cancel(with: .goingAway)
      self.socket = nil
      sentEnvelope = false
      throw mappedError
    }
  }

  public func close() async {
    socket?.cancel(with: .normalClosure)
    socket = nil
    sentEnvelope = false
  }

  private enum FailurePhase {
    case authentication
    case negotiation
  }

  private func mapped(
    _ error: Error,
    socket: any WebRTCWebSocketDriving,
    phase: FailurePhase
  ) -> Error {
    if (error as? URLError)?.code == .timedOut { return error }
    if let transportError = error as? PeerTransportError {
      if transportError == .unauthorized, phase == .negotiation {
        return PeerTransportError.directConnectionUnavailable
      }
      return transportError
    }
    if phase == .authentication, socket.closeCode == .policyViolation {
      return PeerTransportError.unauthorized
    }
    return PeerTransportError.directConnectionUnavailable
  }

  private func isPayloadFreeReady(_ message: WebRTCWebSocketMessage) -> Bool {
    let data: Data
    switch message {
    case let .string(text): data = Data(text.utf8)
    case let .data(value): data = value
    }
    guard data.count <= PeerRPCEnvelope.maximumFrameBytes,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          object.count == 1 else {
      return false
    }
    return object["type"] as? String == "ready"
  }

  private nonisolated static func makeRendezvousURL(_ accountServiceURL: URL) throws -> URL {
    guard var components = URLComponents(
      url: accountServiceURL.appendingPathComponent("v1/rendezvous"),
      resolvingAgainstBaseURL: false
    ) else {
      throw PeerTransportError.invalidConfiguration
    }
    switch components.scheme?.lowercased() {
    case "https": components.scheme = "wss"
    case "wss": break
    default: throw PeerTransportError.invalidConfiguration
    }
    guard let rendezvousURL = components.url else {
      throw PeerTransportError.invalidConfiguration
    }
    return rendezvousURL
  }
}

private func withWebRTCSignalingTimeout<Value: Sendable>(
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
      if result.resume(throwing: URLError(.timedOut)) {
        operationTask.cancel()
      }
    }
  }
}
