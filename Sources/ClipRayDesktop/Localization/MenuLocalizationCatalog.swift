import Foundation
// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore

enum MenuLocalizationCatalog {
  private static let top = ["desktop.menu.file","desktop.menu.edit","desktop.menu.view","desktop.menu.window","desktop.menu.help"]
  private static let items = [
    "desktop.menu.newWindow",
    "desktop.menu.closeWindow",
    "desktop.menu.close",
    "desktop.menu.closeAll",
    "desktop.menu.minimize",
    "desktop.menu.minimizeAll",
    "desktop.menu.zoom",
    "desktop.menu.zoomAll",
    "desktop.menu.fill",
    "desktop.menu.center",
    "desktop.menu.moveAndResize",
    "desktop.menu.halves",
    "desktop.menu.quarters",
    "desktop.menu.arrange",
    "desktop.menu.left",
    "desktop.menu.right",
    "desktop.menu.top",
    "desktop.menu.bottom",
    "desktop.menu.topLeft",
    "desktop.menu.topRight",
    "desktop.menu.bottomLeft",
    "desktop.menu.bottomRight",
    "desktop.menu.leftAndRight",
    "desktop.menu.leftAndQuarters",
    "desktop.menu.rightAndLeft",
    "desktop.menu.rightAndQuarters",
    "desktop.menu.topAndBottom",
    "desktop.menu.topAndQuarters",
    "desktop.menu.bottomAndTop",
    "desktop.menu.bottomAndQuarters",
    "desktop.menu.returnToPreviousSize",
    "desktop.menu.moveWindowToLeftSideOfScreen",
    "desktop.menu.moveWindowToRightSideOfScreen",
    "desktop.menu.moveWindowToTopOfScreen",
    "desktop.menu.moveWindowToBottomOfScreen",
    "desktop.menu.fullScreenTile",
    "desktop.menu.tileWindowToLeftOfScreen",
    "desktop.menu.tileWindowToRightOfScreen",
    "desktop.menu.replaceTiledWindow",
    "desktop.menu.removeWindowFromSet",
    "desktop.menu.bringAllToFront",
    "desktop.menu.arrangeInFront",
    "desktop.menu.showPreviousTab",
    "desktop.menu.showNextTab",
    "desktop.menu.moveTabToNewWindow",
    "desktop.menu.mergeAllWindows",
    "desktop.menu.leftOfScreen",
    "desktop.menu.rightOfScreen",
    "desktop.menu.services",
    "desktop.menu.hideReelada",
    "desktop.menu.hideOthers",
    "desktop.menu.showAll",
    "desktop.menu.aboutReelada",
    "desktop.menu.settingsPrompt",
    "desktop.menu.preferencesPrompt",
    "desktop.menu.quitReelada",
    "desktop.menu.quitAndKeepWindows",
    "desktop.menu.showTabBar",
    "desktop.menu.hideTabBar",
    "desktop.menu.showAllTabs",
    "desktop.menu.enterFullScreen",
    "desktop.menu.exitFullScreen",
    "desktop.menu.showToolbar",
    "desktop.menu.hideToolbar",
    "desktop.menu.customizeToolbarPrompt",
    "desktop.menu.undo",
    "desktop.menu.redo",
    "desktop.menu.cut",
    "desktop.menu.copy",
    "desktop.menu.paste",
    "desktop.menu.pasteAndMatchStyle",
    "desktop.menu.delete",
    "desktop.menu.selectAll",
    "desktop.menu.deselectAll",
    "desktop.menu.autofill",
    "desktop.menu.startDictation",
    "desktop.menu.emojiAndSymbols",
    "desktop.menu.reeladaHelp",
    "desktop.menu.contactPrompt",
    "desktop.menu.passwordsPrompt",
    "desktop.menu.creditCardPrompt"
  ]
  private static let catalog = AppStrings.catalog
  // AppKit can rebuild an item in a different language on activation.
  private static func index(_ keys: [String]) -> [String:String] {
    var result = [String:String]()
    for key in keys {
      for table in catalog.tables.values {
        if let title = table[key] { result[title] = key }
      }
    }
    return result
  }
  private static let headers = index(top)
  private static let commands = index(items)
  static func topLevelTitle(for title: String, language: AppLanguage) -> String? {
    headers[title].map { catalog.text($0, language: language) }
  }
  static func itemTitle(for title: String, language: AppLanguage) -> String? {
    if let key = commands[title] { return catalog.text(key, language: language) }
    let key = "desktop.menu.moveToScreen"
    for table in catalog.tables.values {
      guard let pattern = table[key], let range = pattern.range(of: "{screen}") else { continue }
      let prefix = pattern[..<range.lowerBound], suffix = pattern[range.upperBound...]
      if title.hasPrefix(prefix), title.hasSuffix(suffix), title.count > prefix.count + suffix.count {
        let name = String(title.dropFirst(prefix.count).dropLast(suffix.count))
        return catalog.text(key, language: language, values: ["screen": name])
      }
    }
    return nil
  }
}
