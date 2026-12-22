// SPDX-License-Identifier: Apache-2.0
import Foundation
import CryptoKit

/// Match only already-mounted SMB shares; never initiate a network connection.
public struct MountedShareHint: Codable, Equatable, Sendable {
  private let identities: [String]
  let relative: String
  let directory: Bool

  public init(hosts: [String], share: String, relative: String, directory: Bool) {
    identities = hosts.map { Self.key($0, share) }.sorted()
    self.relative = relative
    self.directory = directory
  }

  private static func key(_ host: String, _ share: String) -> String {
    Data(SHA256.hash(data: Data((host.lowercased() + "/" + share).utf8))).base64EncodedString()
  }

  public func resolve(_ mount: URL, origin: URL) -> URL? {
    guard mount.isFileURL, origin.scheme == "smb", let host = origin.host,
          origin.pathComponents.count == 2,
          identities.contains(Self.key(host, origin.lastPathComponent)) else { return nil }
    if relative.isEmpty { return directory ? mount : nil }
    let parts = relative.components(separatedBy: "/")
    guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains("\0") }) else { return nil }
    return mount.appendingPathComponent(relative, isDirectory: directory)
  }

  public func mountedURL() -> URL? {
    let key = URLResourceKey.volumeURLForRemountingKey
    let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [key], options: [.skipHiddenVolumes]) ?? []
    for mount in volumes {
      guard let origin = try? mount.resourceValues(forKeys:[key]).volumeURLForRemounting,
            let result = resolve(mount, origin: origin) else { continue }
      return result
    }
    return nil
  }
}
