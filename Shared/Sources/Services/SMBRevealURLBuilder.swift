// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum SMBRevealURLError: Error, Equatable, Sendable {
  case invalidShareRoot
  case invalidRelativePath
}

/// Builds a Finder-safe SMB URL from a Node-provided relative output path.
///
/// The Node never supplies an absolute local path to Desktop. This builder is
/// deliberately the final validation boundary before Desktop asks Finder to
/// open a remote file.
public enum SMBRevealURLBuilder {
  public static func url(shareRoot: URL, relativePath: String) throws -> URL {
    guard var components = URLComponents(url: shareRoot, resolvingAgainstBaseURL: false),
          components.scheme?.caseInsensitiveCompare("smb") == .orderedSame,
          let host = components.host, !host.isEmpty,
          components.user == nil,
          components.password == nil,
          components.query == nil,
          components.fragment == nil else {
      throw SMBRevealURLError.invalidShareRoot
    }

    let rootSegments = try validatedSegments(
      components.percentEncodedPath,
      kind: .shareRoot,
      allowsLeadingAndTrailingSeparators: true
    )
    guard !rootSegments.isEmpty else {
      throw SMBRevealURLError.invalidShareRoot
    }

    let outputSegments = try validatedSegments(
      relativePath,
      kind: .relativePath,
      allowsLeadingAndTrailingSeparators: false
    )

    components.scheme = "smb"
    components.host = host
    components.path = "/" + (rootSegments + outputSegments).joined(separator: "/")
    components.query = nil
    components.fragment = nil
    guard let result = components.url else {
      throw SMBRevealURLError.invalidShareRoot
    }
    return result
  }

  private enum PathKind {
    case shareRoot
    case relativePath

    var error: SMBRevealURLError {
      switch self {
      case .shareRoot: .invalidShareRoot
      case .relativePath: .invalidRelativePath
      }
    }
  }

  private static func validatedSegments(
    _ path: String,
    kind: PathKind,
    allowsLeadingAndTrailingSeparators: Bool
  ) throws -> [String] {
    guard !path.isEmpty,
          !path.contains("\\"),
          !path.contains("?"),
          !path.contains("#") else {
      throw kind.error
    }

    if !allowsLeadingAndTrailingSeparators,
       (path.hasPrefix("/") || path.hasSuffix("/") || isWindowsAbsolutePath(path)) {
      throw kind.error
    }

    // Collapse duplicate separators before evaluating the individual path
    // components. This canonical form is the only path we return to Finder.
    let rawSegments = path.split(separator: "/", omittingEmptySubsequences: true)
    guard !rawSegments.isEmpty else {
      throw kind.error
    }

    return try rawSegments.map { rawSegment in
      let segment = try fullyPercentDecoded(String(rawSegment), error: kind.error)
      guard !segment.isEmpty,
            segment != ".",
            segment != "..",
            !segment.contains("/"),
            !segment.contains("\\"),
            !segment.contains("?"),
            !segment.contains("#") else {
        throw kind.error
      }
      return segment
    }
  }

  private static func isWindowsAbsolutePath(_ path: String) -> Bool {
    let bytes = Array(path.utf8)
    guard bytes.count >= 3,
          (65...90).contains(bytes[0]) || (97...122).contains(bytes[0]),
          bytes[1] == 58 else {
      return false
    }
    return bytes[2] == 47 || bytes[2] == 92
  }

  /// Decode repeatedly so `%252e%252e` cannot bypass the traversal check.
  private static func fullyPercentDecoded(
    _ value: String,
    error: SMBRevealURLError
  ) throws -> String {
    var decoded = value
    for _ in 0..<8 where decoded.contains("%") {
      guard let next = decoded.removingPercentEncoding else {
        throw error
      }
      if next == decoded {
        break
      }
      decoded = next
    }
    guard !decoded.contains("%") else {
      throw error
    }
    return decoded
  }
}
