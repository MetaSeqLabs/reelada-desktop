// SPDX-License-Identifier: Apache-2.0
import Foundation

public struct LanguageCatalog: Sendable {
  public let tables: [String:[String:String]]
  public init(tables: [String:[String:String]]) { self.tables = tables }

  public init(bundle: Bundle) {
    var result = [String:[String:String]]()
    for language in AppLanguage.allCases where language != .system {
      let tag = language.rawValue
      guard let url = bundle.url(forResource: tag, withExtension: "json", subdirectory: "locales"),
            let data = try? Data(contentsOf: url),
            let strings = try? JSONDecoder().decode([String:String].self, from: data) else { continue }
      result[tag] = strings
    }
    self.init(tables: result)
  }

  public func text(_ key: String, language: AppLanguage, values: [String:String] = [:]) -> String {
    guard let base = tables["en"]?[key], !base.isEmpty else { return "Missing language resource: " + key }
    let value = tables[language.resolved.rawValue]?[key] ?? ""
    var output = value.isEmpty ? base : value
    guard !values.isEmpty else { return output }
    // Work right to left on the original template. Inserted values are never parsed.
    let original = output as NSString
    let pattern = try! NSRegularExpression(pattern: #"\{([a-zA-Z][a-zA-Z0-9_]*)\}"#)
    for match in pattern.matches(in: output, range: NSRange(location: 0, length: original.length)).reversed() {
      if let replacement = values[original.substring(with: match.range(at: 1))] {
        output = (output as NSString).replacingCharacters(in: match.range, with: replacement)
      }
    }
    return output
  }
}
