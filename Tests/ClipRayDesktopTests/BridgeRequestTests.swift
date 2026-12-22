// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import ClipRayDesktop

final class BridgeRequestTests: XCTestCase {
  func testRejectsNonHTTPSRequestURL() throws {
    let request = BridgeRequest(
      action: .download,
      sourceURL: URL(string: "http://example.com")!,
      pageURL: nil,
      screenPoint: nil
    )

    XCTAssertThrowsError(try request.validated())
  }

  func testRejectsUnsupportedHTTPSDownloadSourceURL() throws {
    let request = BridgeRequest(
      action: .download,
      sourceURL: URL(string: "https://vimeo.com/123456")!,
      pageURL: nil,
      screenPoint: nil
    )

    XCTAssertThrowsError(try request.validated()) { error in
      XCTAssertEqual(error as? BridgeRequestValidationError, .unsupportedSourceURL)
    }
  }

  func testAcceptsSupportedPlatformDownloadSourceURL() throws {
    let request = BridgeRequest(
      action: .download,
      sourceURL: URL(string: "https://www.youtube.com/watch?v=example")!,
      pageURL: nil,
      screenPoint: nil
    )

    XCTAssertEqual(try request.validated(), request)
  }

  func testAcceptsPornhubVideoPageURL() throws {
    let request = BridgeRequest(
      action: .download,
      sourceURL: URL(string: "https://www.pornhub.com/view_video.php?viewkey=example")!,
      pageURL: nil,
      screenPoint: nil
    )

    XCTAssertEqual(try request.validated(), request)
  }

  func testAcceptsDirectMediaSourceWithSupportedPageContext() throws {
    let request = BridgeRequest(
      action: .download,
      sourceURL: URL(string: "https://r1---sn-example.googlevideo.com/videoplayback?id=example")!,
      pageURL: URL(string: "https://www.youtube.com/watch?v=example")!,
      screenPoint: nil
    )

    XCTAssertEqual(try request.validated(), request)
  }

  func testRejectsArbitrarySourceWithForgedSupportedPageContext() throws {
    let request = BridgeRequest(
      action: .download,
      sourceURL: URL(string: "https://attacker.example/payload.mp4")!,
      pageURL: URL(string: "https://www.youtube.com/watch?v=example")!,
      screenPoint: nil
    )

    XCTAssertThrowsError(try request.validated()) { error in
      XCTAssertEqual(error as? BridgeRequestValidationError, .unsupportedSourceURL)
    }
  }

  func testAcceptsMappedTwitterAndInstagramDirectMediaSources() throws {
    let twitter = BridgeRequest(
      action: .download,
      sourceURL: URL(string: "https://video.twimg.com/ext_tw_video/example.mp4")!,
      pageURL: URL(string: "https://x.com/example/status/1")!,
      screenPoint: nil
    )
    let instagram = BridgeRequest(
      action: .download,
      sourceURL: URL(string: "https://scontent.cdninstagram.com/o1/v/t16/f1/m69/example.mp4")!,
      pageURL: URL(string: "https://www.instagram.com/reel/example/")!,
      screenPoint: nil
    )

    XCTAssertEqual(try twitter.validated(), twitter)
    XCTAssertEqual(try instagram.validated(), instagram)
  }

  func testAcceptsPornhubDirectMediaWithPornhubPageContext() throws {
    let request = BridgeRequest(
      action: .download,
      sourceURL: URL(string: "https://cv.phncdn.com/videos/example.mp4")!,
      pageURL: URL(string: "https://www.pornhub.com/view_video.php?viewkey=example")!,
      screenPoint: nil
    )

    XCTAssertEqual(try request.validated(), request)
  }

  func testRejectsCredentialBearingDownloadSourceURL() throws {
    let request = BridgeRequest(
      action: .download,
      sourceURL: URL(string: "https://user:secret@www.youtube.com/watch?v=example")!,
      pageURL: nil,
      screenPoint: nil
    )

    XCTAssertThrowsError(try request.validated()) { error in
      XCTAssertEqual(error as? BridgeRequestValidationError, .credentialBearingSourceURL)
    }
  }

  func testRejectsCredentialBearingPageURL() throws {
    let request = BridgeRequest(
      action: .download,
      sourceURL: URL(string: "https://r1---sn-example.googlevideo.com/videoplayback?id=example")!,
      pageURL: URL(string: "https://user:secret@www.youtube.com/watch?v=example")!,
      screenPoint: nil
    )

    XCTAssertThrowsError(try request.validated()) { error in
      XCTAssertEqual(error as? BridgeRequestValidationError, .credentialBearingPageURL)
    }
  }
}
