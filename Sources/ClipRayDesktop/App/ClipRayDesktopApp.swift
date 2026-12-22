// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import ClipRayCore

@main
struct ClipRayDesktopApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @StateObject private var store: DownloadStore
  @StateObject private var settings: SettingsStore
  @State private var nodeConnection: NodeConnectionStore

  init() {
    let settings = SettingsStore()
    let store = DownloadStore(
      downloader: DownloaderService(browserCookieSource: settings.browserPolicy),
      settings: settings.settings
    )
    let nodeConnection = NodeConnectionStore()
    _settings = StateObject(wrappedValue: settings)
    _store = StateObject(wrappedValue: store)
    _nodeConnection = State(initialValue: nodeConnection)
  }

  var body: some Scene {
    let strings = AppStrings(language: settings.settings.language)

    WindowGroup(id: "main") {
      ContentView(store: store, settings: settings, nodeConnection: nodeConnection)
        .task {
          appDelegate.applyMenuLanguage(settings.settings.language)
          appDelegate.downloadStore = store
          await store.loadPersistedTasks()
        }
        .onChange(of: settings.settings) { _, newSettings in
          appDelegate.applyMenuLanguage(newSettings.language)
        }
        .onAppear {
          // SwiftUI installs the standard application menus after the scene
          // is mounted; apply once more after that installation completes.
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            appDelegate.applyMenuLanguage(settings.settings.language)
          }
        }
        .onDisappear {
          nodeConnection.stopPolling()
        }
    }

    Settings {
      SettingsView(settings: settings)
    }

    MenuBarExtra("Reelada Community", systemImage: "arrow.down.circle") {
      Button(strings.openClipRay) {
        showMainWindow()
      }

      Divider()

      Button(strings.quitClipRay) {
        NSApp.terminate(nil)
      }
    }
  }

  private func showMainWindow() {
    NSApp.activate(ignoringOtherApps: true)
    NSApp.windows.first(where: { $0.identifier?.rawValue == "main" })?.makeKeyAndOrderFront(nil)
  }
}
