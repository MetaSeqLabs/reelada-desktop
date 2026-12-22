// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum AudioNotice: String, Codable, Sendable {
  case copyright, originalSilent, unknown

  // Only the enum survives inspection. Page bodies may contain signed URLs.
  static func classify(lines: [Data], id: String?) -> Self {
    guard let id, !id.isEmpty else { return .unknown }
    for line in lines where line.count <= 16_777_216 && line.first != 123 {
      guard let bytes = Data(base64Encoded: line),
            let page = String(data: bytes, encoding: .utf8),
            page.contains("should_mute_audio") else { continue }
      for part in page.components(separatedBy: "<script") where part.contains("should_mute_audio") {
        let json = part.hasPrefix("{") ? part[...] : part.drop(while: { $0 != ">" }).dropFirst().prefix(while: { $0 != "<" })
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { continue }
        if let result = evidence(root, id: id) { return result }
      }
    }
    return .unknown
  }

  private static func evidence(_ value: Any, id: String) -> Self? {
    typealias Object = [String: Any]
    if let object = value as? Object {
      if (object["code"] as? String ?? object["shortcode"] as? String) == id,
         object["has_audio"] as? Bool == false,
         let clips = object["clips_metadata"] as? Object,
         let music = clips["music_info"] as? Object,
         let info = music["music_consumption_info"] as? Object,
         let muted = info["should_mute_audio"] as? Bool {
        let reason = (info["should_mute_audio_reason"] as? String ?? "").lowercased()
        if muted && ["licens", "copyright", "rights holder", "版权"].contains(where: reason.contains) { return .copyright }
        if !muted && reason.isEmpty { return .originalSilent }
      }
      for child in object.values {
        if let match = evidence(child, id: id) { return match }
      }
    } else if let items = value as? [Any] {
      for child in items {
        if let match = evidence(child, id: id) { return match }
      }
    }
    return nil
  }
}
