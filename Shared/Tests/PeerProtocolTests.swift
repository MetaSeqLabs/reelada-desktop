// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import XCTest
@testable import ClipRayCore

final class PeerProtocolTests: XCTestCase {
  func testTCPRejectsUngrantableLANFrame() throws {
    let frame = try PeerRPCEnvelope.request(.browserSessionUpload(.fixture)).encodedData()
    XCTAssertThrowsError(try PeerRPCEnvelope.receive(frame, transport: .tcp))
  }
  func testRemoteTransportRejectsCookieUploadWithoutSessionGrant() throws {
    XCTAssertThrowsError(try PeerRPCEnvelope.remoteRequest(.browserSessionUpload(.fixture))) { error in
      XCTAssertEqual(error as? PeerProtocolError, .remoteCookieTransferUnavailable)
    }
  }

  func testRemoteTransportAllowsCookieUploadWithSessionGrant() throws {
    XCTAssertNoThrow(try PeerRPCEnvelope.remoteRequest(
      .browserSessionUpload(.fixture),
      allowBrowserSessionTransfer: true
    ))
  }

  func testReceivingWebRTCFrameRejectsBrowserSessionUploadWithoutSessionGrant() throws {
    let lanEnvelope = try PeerRPCEnvelope.request(.browserSessionUpload(.fixture))

    XCTAssertThrowsError(try PeerRPCEnvelope.receive(lanEnvelope.encodedData(), transport: .webRTC)) { error in
      XCTAssertEqual(error as? PeerProtocolError, .remoteCookieTransferUnavailable)
    }
  }

  func testReceivingWebRTCFrameAllowsBrowserSessionUploadWithSessionGrant() throws {
    let envelope = try PeerRPCEnvelope.remoteRequest(
      .browserSessionUpload(.fixture),
      allowBrowserSessionTransfer: true
    )

    XCTAssertNoThrow(try PeerRPCEnvelope.receive(
      envelope.encodedData(),
      transport: .webRTC,
      allowBrowserSessionTransfer: true
    ))
  }

  func testEnvelopeRoundTripsVersionedRequestWithUUIDRequestID() throws {
    let request = try CreateNodeTaskRequest(
      sourceURL: URL(string: "https://example.com/video")!,
      destinationID: UUID(),
      outputMode: .mergedVideo,
      selectedFormatID: nil,
      selectedAudioTrackID: nil,
      selectedSubtitleIDs: []
    )
    let envelope = try PeerRPCEnvelope.request(.createTask(request))

    let decoded = try PeerRPCEnvelope.decode(envelope.encodedData())

    XCTAssertEqual(decoded, envelope)
    XCTAssertNotNil(UUID(uuidString: envelope.requestID.uuidString))
    XCTAssertEqual(envelope.protocolVersion, PeerRPCEnvelope.currentProtocolVersion)
  }

  func testEnvelopeRejectsFramesLargerThan256KiB() throws {
    let event = PeerRPCEvent.taskStatus(NodeTaskSnapshot(
      id: UUID(),
      sourceURL: URL(string: "https://example.com/video")!,
      state: .failed,
      title: String(repeating: "x", count: PeerRPCEnvelope.maximumFrameBytes),
      selectedFormatID: nil,
      progress: nil,
      downloadSpeed: nil,
      failureMessage: nil,
      outputRelativePath: nil
    ))
    let envelope = try PeerRPCEnvelope.event(event)

    XCTAssertThrowsError(try envelope.encodedData()) { error in
      XCTAssertEqual(error as? PeerProtocolError, .frameTooLarge)
    }
    XCTAssertThrowsError(try PeerRPCEnvelope.decode(Data(repeating: 0, count: PeerRPCEnvelope.maximumFrameBytes + 1))) { error in
      XCTAssertEqual(error as? PeerProtocolError, .frameTooLarge)
    }
  }

  func testEnvelopeRejectsUnsupportedProtocolVersion() throws {
    let envelope = PeerRPCEnvelope(
      protocolVersion: PeerRPCEnvelope.currentProtocolVersion + 1,
      requestID: UUID(),
      payload: .request(.status)
    )

    XCTAssertThrowsError(try envelope.encodedData()) { error in
      XCTAssertEqual(error as? PeerProtocolError, .unsupportedProtocol)
    }
    XCTAssertThrowsError(try PeerRPCEnvelope.decode(JSONEncoder().encode(envelope))) { error in
      XCTAssertEqual(error as? PeerProtocolError, .unsupportedProtocol)
    }
  }
}

private extension NodeBrowserSessionPayload {
  static var fixture: Self {
    try! Self(cookies: [
      NodeBrowserSessionCookie(
        domain: ".youtube.com",
        name: "SID",
        value: "session",
        path: "/",
        secure: true,
        expirationDate: nil
      )
    ])
  }
}
