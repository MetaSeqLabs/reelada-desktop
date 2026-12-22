// SPDX-License-Identifier: Apache-2.0
import Combine
import Foundation

public enum FloatingBubbleEdge: String, Codable, CaseIterable, Sendable {
  case left
  case right
  case free

}

public struct FloatingBubblePosition: Codable, Equatable, Sendable {
  public var x: Double
  public var y: Double

  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }
}

public struct AppSettings: Codable, Equatable, Sendable {
  public static let defaultMaximumConcurrentDownloads = 3
  public static let validConcurrentDownloadRange = 1...8

  public var downloadDirectory: URL
  public var destinations: [DownloadDestination]
  public var selectedDestinationID: UUID?
  public var maximumConcurrentDownloads: Int
  public var showFloatingBubble: Bool
  public var browserCookieSource: BrowserCookieSource
  public var useChromeYouTubeSession: Bool
  public var useBrowserSessionsForNode: Bool
  public var language: AppLanguage
  public var floatingBubbleSize: Double
  public var floatingBubbleEdge: FloatingBubbleEdge
  public var floatingBubblePosition: FloatingBubblePosition?

  public init(
    downloadDirectory: URL = Self.defaultDownloadDirectory,
    destinations: [DownloadDestination]? = nil,
    selectedDestinationID: UUID? = nil,
    maximumConcurrentDownloads: Int = Self.defaultMaximumConcurrentDownloads,
    showFloatingBubble: Bool = true,
    browserCookieSource: BrowserCookieSource = .none,
    useChromeYouTubeSession: Bool = false,
    useBrowserSessionsForNode: Bool = false,
    language: AppLanguage = .system,
    floatingBubbleSize: Double = 64,
    floatingBubbleEdge: FloatingBubbleEdge = .free,
    floatingBubblePosition: FloatingBubblePosition? = nil
  ) {
    let normalized = Self.normalizedDestinations(
      destinations: destinations ?? Self.migratedDestinations(from: downloadDirectory),
      selectedDestinationID: selectedDestinationID,
      legacyDirectory: downloadDirectory
    )
    self.destinations = normalized.destinations
    self.selectedDestinationID = normalized.selectedDestinationID
    self.downloadDirectory = normalized.selectedDestination.directoryURL
    self.maximumConcurrentDownloads = maximumConcurrentDownloads
    self.showFloatingBubble = showFloatingBubble
    self.browserCookieSource = browserCookieSource
    self.useChromeYouTubeSession = useChromeYouTubeSession
    self.useBrowserSessionsForNode = useBrowserSessionsForNode
    self.language = language
    self.floatingBubbleSize = floatingBubbleSize
    self.floatingBubbleEdge = floatingBubbleEdge
    self.floatingBubblePosition = floatingBubblePosition
  }

  public static var defaultDownloadDirectory: URL {
    FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads", isDirectory: true)
  }

  public static var builtInDownloadsDestination: DownloadDestination {
    DownloadDestination(name: "Downloads", directoryURL: defaultDownloadDirectory, isBuiltIn: true)
  }

  public var resolvedDestination: DownloadDestination {
    destinations.first(where: { $0.id == selectedDestinationID })
      ?? destinations.first(where: \.isBuiltIn)
      ?? Self.builtInDownloadsDestination
  }

  public mutating func addDestination(directoryURL: URL, name: String? = nil) {
    let normalizedURL = directoryURL.standardizedFileURL
    if let existing = destinations.first(where: { $0.directoryURL == normalizedURL }) {
      selectedDestinationID = existing.id
    } else {
      let destination = DownloadDestination(
        name: name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
          ? name!.trimmingCharacters(in: .whitespacesAndNewlines)
          : normalizedURL.lastPathComponent,
        directoryURL: normalizedURL
      )
      destinations.append(destination)
      selectedDestinationID = destination.id
    }
    downloadDirectory = resolvedDestination.directoryURL
  }

  public mutating func selectDestination(id: UUID) {
    guard destinations.contains(where: { $0.id == id }) else { return }
    selectedDestinationID = id
    downloadDirectory = resolvedDestination.directoryURL
  }

  public mutating func removeDestination(id: UUID) {
    guard let destination = destinations.first(where: { $0.id == id }), !destination.isBuiltIn else { return }
    destinations.removeAll { $0.id == id }
    if selectedDestinationID == id {
      selectedDestinationID = destinations.first(where: \.isBuiltIn)?.id
    }
    downloadDirectory = resolvedDestination.directoryURL
  }

  public func clamped() -> Self {
    var settings = self
    settings.maximumConcurrentDownloads = Self.validConcurrentDownloadRange.clamp(
      settings.maximumConcurrentDownloads
    )
    settings.floatingBubbleSize = min(max(settings.floatingBubbleSize, 48), 120)
    let normalized = Self.normalizedDestinations(
      destinations: settings.destinations,
      selectedDestinationID: settings.selectedDestinationID,
      legacyDirectory: settings.downloadDirectory
    )
    settings.destinations = normalized.destinations
    settings.selectedDestinationID = normalized.selectedDestinationID
    settings.downloadDirectory = normalized.selectedDestination.directoryURL
    return settings
  }

  private static func migratedDestinations(from directory: URL) -> [DownloadDestination] {
    let normalizedDirectory = directory.standardizedFileURL
    let builtIn = builtInDownloadsDestination
    guard normalizedDirectory != builtIn.directoryURL else { return [builtIn] }
    return [
      builtIn,
      DownloadDestination(name: normalizedDirectory.lastPathComponent, directoryURL: normalizedDirectory),
    ]
  }

  private static func normalizedDestinations(
    destinations: [DownloadDestination],
    selectedDestinationID: UUID?,
    legacyDirectory: URL
  ) -> (destinations: [DownloadDestination], selectedDestinationID: UUID?, selectedDestination: DownloadDestination) {
    var normalized = destinations.reduce(into: [DownloadDestination]()) { result, destination in
      guard !result.contains(where: { $0.directoryURL == destination.directoryURL }) else { return }
      result.append(destination)
    }
    let builtIn = builtInDownloadsDestination
    if !normalized.contains(where: \.isBuiltIn) {
      normalized.insert(builtIn, at: 0)
    }
    if normalized.isEmpty {
      normalized = migratedDestinations(from: legacyDirectory)
    }
    let selected = normalized.first(where: { $0.id == selectedDestinationID })
      ?? normalized.first(where: { $0.directoryURL == legacyDirectory.standardizedFileURL })
      ?? normalized.first(where: \.isBuiltIn)
      ?? builtIn
    return (normalized, selected.id, selected)
  }

  private enum CodingKeys: String, CodingKey {
    case downloadDirectory, destinations, selectedDestinationID, maximumConcurrentDownloads, showFloatingBubble, browserCookieSource, useChromeYouTubeSession, useBrowserSessionsForNode, language
    case floatingBubbleSize, floatingBubbleEdge, floatingBubblePosition
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let legacyDirectory = try container.decodeIfPresent(URL.self, forKey: .downloadDirectory) ?? Self.defaultDownloadDirectory
    let normalized = Self.normalizedDestinations(
      destinations: try container.decodeIfPresent([DownloadDestination].self, forKey: .destinations) ?? Self.migratedDestinations(from: legacyDirectory),
      selectedDestinationID: try container.decodeIfPresent(UUID.self, forKey: .selectedDestinationID),
      legacyDirectory: legacyDirectory
    )
    downloadDirectory = normalized.selectedDestination.directoryURL
    destinations = normalized.destinations
    selectedDestinationID = normalized.selectedDestinationID
    maximumConcurrentDownloads = try container.decode(Int.self, forKey: .maximumConcurrentDownloads)
    showFloatingBubble = try container.decodeIfPresent(Bool.self, forKey: .showFloatingBubble) ?? true
    browserCookieSource = try container.decodeIfPresent(BrowserCookieSource.self, forKey: .browserCookieSource) ?? .none
    useChromeYouTubeSession = try container.decodeIfPresent(Bool.self, forKey: .useChromeYouTubeSession) ?? false
    useBrowserSessionsForNode = try container.decodeIfPresent(Bool.self, forKey: .useBrowserSessionsForNode) ?? false
    language = (try? container.decode(AppLanguage.self, forKey: .language)) ?? .system
    floatingBubbleSize = try container.decodeIfPresent(Double.self, forKey: .floatingBubbleSize) ?? 64
    floatingBubbleEdge = try container.decodeIfPresent(FloatingBubbleEdge.self, forKey: .floatingBubbleEdge) ?? .free
    floatingBubblePosition = try container.decodeIfPresent(FloatingBubblePosition.self, forKey: .floatingBubblePosition)
  }
}

@MainActor
public final class SettingsStore: ObservableObject {
  public static let storageKey = "org.reelada.community.settings"

  // Both scenes share this policy even when the main window is closed.
  public let browserPolicy = BrowserCookieSourceStore()
  private let defaults: UserDefaults
  private var isNormalizingSettings = false
  @Published public var settings: AppSettings {
    didSet {
      guard !isNormalizingSettings else { return }

      let clampedSettings = settings.clamped()
      if settings != clampedSettings {
        isNormalizingSettings = true
        settings = clampedSettings
        isNormalizingSettings = false
      }
      syncBrowserPolicy(clampedSettings)
      persist(clampedSettings)
    }
  }

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let storedSettings = defaults.data(forKey: Self.storageKey)
      .flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) }
    settings = (storedSettings ?? AppSettings()).clamped()

    syncBrowserPolicy(settings)
    if let storedSettings, storedSettings != settings {
      persist(settings)
    }
  }

  private func syncBrowserPolicy(_ value: AppSettings) {
    browserPolicy.update(value.browserCookieSource, usesChromeYouTubeSession: value.useChromeYouTubeSession)
  }

  private func persist(_ settings: AppSettings) {
    guard let data = try? JSONEncoder().encode(settings) else { return }
    defaults.set(data, forKey: Self.storageKey)
  }
}

private extension ClosedRange where Bound == Int {
  func clamp(_ value: Int) -> Int {
    Swift.min(Swift.max(value, lowerBound), upperBound)
  }
}
