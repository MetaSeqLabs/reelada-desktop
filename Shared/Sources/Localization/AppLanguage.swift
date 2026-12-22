// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum AppLanguage: String, CaseIterable, Codable, Sendable {
  case english = "en"
  case simplifiedChinese = "zh-Hans"
  case system
  case traditionalChinese = "zh-Hant"
  case japanese = "ja", korean = "ko", german = "de", french = "fr"
  case spanish = "es", portuguese = "pt-BR", russian = "ru"

  public static func resolve(_ preferred: [String]) -> Self {
    for identifier in preferred {
      let parts = identifier.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" })
      guard let base = parts.first else { continue }
      if base == "zh" {
        if parts.contains("hans") { return .simplifiedChinese }
        return parts.contains(where: { ["hant", "tw", "hk", "mo"].contains($0) }) ? .traditionalChinese : .simplifiedChinese
      }
      if base == "pt" { return .portuguese }
      if let value = Self(rawValue: String(base)), value != .system { return value }
    }
    return .english
  }

  public var resolved: Self { self == .system ? Self.resolve(Locale.preferredLanguages) : self }
  public var nativeName: String {
    switch self {
    case .english: "English"
    case .simplifiedChinese: "简体中文"
    case .traditionalChinese: "繁體中文"
    case .japanese: "日本語"
    case .korean: "한국어"
    case .german: "Deutsch"
    case .french: "Français"
    case .spanish: "Español"
    case .portuguese: "Português (Brasil)"
    case .russian: "Русский"
    case .system: "System"
    }
  }
}
