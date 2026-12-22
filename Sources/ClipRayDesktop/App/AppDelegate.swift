// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import ClipRayCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  weak var downloadStore: DownloadStore?

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    downloadStore?.prepareToQuit(sender) ?? .terminateNow
  }

  private var menuLanguage: AppLanguage = .system
  private var isSynchronizingMenus = false

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    let notifications = NotificationCenter.default
    notifications.addObserver(
      self,
      selector: #selector(menuDidBeginTracking(_:)),
      name: NSMenu.didBeginTrackingNotification,
      object: nil
    )
    notifications.addObserver(
      self,
      selector: #selector(menuDidAddItem(_:)),
      name: NSMenu.didAddItemNotification,
      object: nil
    )
    notifications.addObserver(
      self,
      selector: #selector(menuDidChangeItem(_:)),
      name: NSMenu.didChangeItemNotification,
      object: nil
    )
    synchronizeTopLevelMenuTitles()
  }

  // AppKit can recreate standard menus (especially Window) immediately before
  // tracking starts. Keep the menu tree localized at the insertion/change
  // boundary so an English item never reaches the first visible menu frame.
  @objc private func menuDidBeginTracking(_ notification: Notification) {
    guard !isSynchronizingMenus else { return }
    synchronizeTopLevelMenuTitles()
  }

  @objc private func menuDidAddItem(_ notification: Notification) {
    guard !isSynchronizingMenus else { return }
    synchronizeTopLevelMenuTitles()
  }

  @objc private func menuDidChangeItem(_ notification: Notification) {
    guard !isSynchronizingMenus else { return }
    synchronizeTopLevelMenuTitles()
  }

  // NSMenuDelegate is called after AppKit has rebuilt a standard menu but
  // before it is presented. This is the no-flicker synchronization point;
  // notifications remain only as recovery for menus rebuilt later.
  func menuWillOpen(_ menu: NSMenu) {
    localizeMenuItems(in: menu)
    synchronizeTopLevelMenuTitles()
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    localizeMenuItems(in: menu)
    synchronizeTopLevelMenuTitles()
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    // macOS rebuilds standard Window/View menus while activating an app.
    // Apply once after the rebuild, then once more after SwiftUI settles.
    synchronizeTopLevelMenuTitles()
    DispatchQueue.main.async { [weak self] in
      self?.synchronizeTopLevelMenuTitles()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
      self?.synchronizeTopLevelMenuTitles()
    }
  }

  /// SwiftUI's standard top-level menus follow the macOS system language,
  /// while ClipRay has its own in-app language setting. Keep the shell menus
  /// aligned with that setting instead of leaving English labels behind.
  @MainActor
  func applyMenuLanguage(_ language: AppLanguage) {
    menuLanguage = language
    synchronizeTopLevelMenuTitles()
  }

  @MainActor
  private func synchronizeTopLevelMenuTitles() {
    guard !isSynchronizingMenus else { return }
    isSynchronizingMenus = true
    defer { isSynchronizingMenus = false }
    NSApp.mainMenu?.items.forEach { item in
      if let localized = MenuLocalizationCatalog.topLevelTitle(for: item.title, language: menuLanguage) {
        if item.title != localized { item.title = localized }
        if item.submenu?.title != localized { item.submenu?.title = localized }
      }
      if let submenu = item.submenu {
        submenu.delegate = self
        localizeMenuItems(in: submenu)
      }
    }
    NSApp.mainMenu?.delegate = self
  }

  private func localizeMenuItems(in menu: NSMenu) {
    for item in menu.items {
      if item.action == #selector(NSWindow.makeKeyAndOrderFront(_:)) { continue }
      if let localized = MenuLocalizationCatalog.itemTitle(for: item.title, language: menuLanguage) {
        if item.title != localized { item.title = localized }
      }
      if let submenu = item.submenu {
        localizeMenuItems(in: submenu)
      }
    }
  }
}
