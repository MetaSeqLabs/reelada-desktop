// SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import ClipRayCore
final class LanguageTests: XCTestCase {
  func testResolution() {
    for tag in ["zh-HK","zh-MO","zh-TW","zh_Hant_CN"] {
      XCTAssertEqual(AppLanguage.resolve(["xx", tag]), .traditionalChinese)
    }
    XCTAssertEqual(AppLanguage.resolve(["zh-Hans-TW"]), .simplifiedChinese)
    XCTAssertEqual(AppLanguage.resolve(["pt_PT"]).rawValue,"pt-BR")
    XCTAssertEqual(AppLanguage.resolve(["xx"]), .english)
  }
  func testSettingsMigration() throws {
    let settings = AppSettings(downloadDirectory: URL(fileURLWithPath: "/tmp/example"), maximumConcurrentDownloads: 6)
    var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String:Any])
    for tag in ["en","zh-Hans","unknown",""] {
      obj["language"] = tag.isEmpty ? nil : tag
      let saved = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: obj))
      XCTAssertEqual(saved.language.rawValue, ["en","zh-Hans"].contains(tag) ? tag : "system")
      XCTAssertEqual(saved.maximumConcurrentDownloads,6)
      XCTAssertEqual(saved.downloadDirectory,settings.downloadDirectory)
    }
  }
  func testFormatOnce() {
    let c = LanguageCatalog(tables:["en":["key":"{name} {site}"]])
    XCTAssertEqual(c.text("key", language:.traditionalChinese, values:["name":"{site}", "site":"X"]),"{site} X")
  }
}
