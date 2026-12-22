// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum PeerTransportError: Error, Equatable, Sendable {
  case directConnectionUnavailable
  case unauthorized
  case invalidConfiguration
  case invalidFrame
  case frameTooLarge
  case notConnected
  case signalingRejected
}

public enum PeerTransportCloseReason: String, Codable, Equatable, Sendable {
  case completed
  case signedOut
  case remoteClosed
  case transportFailure
}

public enum PeerTransportEvent: Equatable, Sendable {
  case data(Data)
  case closed(PeerTransportCloseReason)
}

public protocol PeerTransporting: AnyObject, Sendable {
  var kind: PeerTransportKind { get }
  var events: AsyncStream<PeerTransportEvent> { get }

  func connect(ticket: PeerSessionTicket) async throws
  func send(_ data: Data) async throws
  func close(reason: PeerTransportCloseReason) async
}

/// Chooses a direct path without ever acquiring a server-relay transport.
/// Only network unavailability permits the LAN-to-WebRTC fallback; ticket and
/// protocol failures remain visible to the caller.
public final class PeerTransportSelector: @unchecked Sendable {
  private let lan: any PeerTransporting
  private let webRTC: any PeerTransporting
  private let stateLock = NSLock()
  private var active: (any PeerTransporting)?

  public init(lan: any PeerTransporting, webRTC: any PeerTransporting) {
    precondition(lan.kind == .lan)
    precondition(webRTC.kind == .webRTC)
    self.lan = lan
    self.webRTC = webRTC
  }

  public var activeKind: PeerTransportKind? {
    stateLock.withLock { active?.kind }
  }

  @discardableResult
  public func connect(ticket: PeerSessionTicket) async throws -> PeerTransportKind {
    do {
      try await lan.connect(ticket: ticket)
      stateLock.withLock { active = lan }
      return .lan
    } catch PeerTransportError.directConnectionUnavailable {
      await lan.close(reason: .transportFailure)
    } catch {
      throw error
    }

    do {
      try await webRTC.connect(ticket: ticket)
      stateLock.withLock { active = webRTC }
      return .webRTC
    } catch {
      stateLock.withLock { active = nil }
      if let transportError = error as? PeerTransportError {
        throw transportError
      }
      throw PeerTransportError.directConnectionUnavailable
    }
  }

  public func send(_ data: Data) async throws {
    guard data.count <= PeerRPCEnvelope.maximumFrameBytes else {
      throw PeerTransportError.frameTooLarge
    }
    guard let transport = stateLock.withLock({ active }) else {
      throw PeerTransportError.notConnected
    }
    try await transport.send(data)
  }

  public func close(reason: PeerTransportCloseReason) async {
    let transport = stateLock.withLock { () -> (any PeerTransporting)? in
      defer { active = nil }
      return active
    }
    await transport?.close(reason: reason)
  }
}
