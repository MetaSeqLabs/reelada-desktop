// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import ClipRayCore

@MainActor
struct SettingsView: View {
  @ObservedObject var settings: SettingsStore
  var youtubeConsent: Binding<Bool> { binding(\.useChromeYouTubeSession) }

  var body: some View {
    let strings = AppStrings(language: settings.settings.language)

    Form {
      Section("Reelada Community " + (Bundle.main.object(forInfoDictionaryKey: "ReeladaVersion") as? String ?? "")) {
        Text(strings.text("common.localModeNoAccountServiceConfigured"))
      }

      Section(strings.downloads) {
        Stepper(
          strings.concurrentDownloads(settings.settings.maximumConcurrentDownloads),
          value: binding(\.maximumConcurrentDownloads),
          in: AppSettings.validConcurrentDownloadRange
        )
        .accessibilityHint(strings.concurrentDownloadsHint)
      }

      Section(strings.general) {
        Picker(strings.appLanguage, selection: binding(\.language)) {
          ForEach(AppLanguage.allCases, id: \.self) { language in
            Text(strings.languageName(language)).tag(language)
          }
        }
      }

      Section(strings.browserSession) {
        Picker(strings.browserCookieSource, selection: binding(\.browserCookieSource)) {
          ForEach(BrowserCookieSource.allCases, id: \.self) { source in
            Text(strings.browserCookieSourceName(source)).tag(source)
          }
        }
        Text(strings.browserCookieSourceHelp)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Section("YouTube") {
        Toggle(strings.useChromeYouTubeSession, isOn: youtubeConsent)
        Text(strings.useChromeYouTubeSessionHelp)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .padding()
    .frame(width: 500, height: 640)
  }

  private func binding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
    Binding(
      get: { settings.settings[keyPath: keyPath] },
      set: { value in
        var updated = settings.settings
        updated[keyPath: keyPath] = value
        settings.settings = updated
      }
    )
  }
}
