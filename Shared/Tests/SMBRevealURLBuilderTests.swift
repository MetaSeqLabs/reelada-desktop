// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ClipRayCore

@Test func buildsSMBURLForCompletedRelativeOutput() throws {
  let url = try SMBRevealURLBuilder.url(
    shareRoot: URL(string: "smb://mac-mini/ClipRayMedia/")!,
    relativePath: "Movies/clip.mp4"
  )

  #expect(url.absoluteString == "smb://mac-mini/ClipRayMedia/Movies/clip.mp4")
}

@Test func normalizesDuplicatePathSeparators() throws {
  let url = try SMBRevealURLBuilder.url(
    shareRoot: URL(string: "smb://mac-mini//ClipRayMedia//")!,
    relativePath: "Movies//clip.mp4"
  )

  #expect(url.absoluteString == "smb://mac-mini/ClipRayMedia/Movies/clip.mp4")
}

@Test func rejectsTraversalAndAbsolutePaths() throws {
  let root = URL(string: "smb://mac-mini/share/")!
  let unsafePaths = [
    "../private/file",
    "Movies/../private/file",
    "/private/file",
    "C:/private/file",
    "Movies/%2e%2e/private/file",
    "Movies/%252e%252e/private/file",
    "Movies/%2Fprivate/file",
  ]

  for path in unsafePaths {
    #expect(throws: SMBRevealURLError.invalidRelativePath) {
      try SMBRevealURLBuilder.url(shareRoot: root, relativePath: path)
    }
  }
}

@Test func rejectsUnsafeSMBShareRoots() {
  let unsafeRoots = [
    "https://mac-mini/share/",
    "smb://user:password@mac-mini/share/",
    "smb://mac-mini/share/?token=secret",
    "smb://mac-mini/share/#fragment",
    "smb://mac-mini/share/%2e%2e/private/",
  ]

  for root in unsafeRoots {
    #expect(throws: SMBRevealURLError.invalidShareRoot) {
      try SMBRevealURLBuilder.url(
        shareRoot: URL(string: root)!,
        relativePath: "Movies/clip.mp4"
      )
    }
  }
}
