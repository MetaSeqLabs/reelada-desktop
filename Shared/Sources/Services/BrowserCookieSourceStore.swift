// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum BrowserCookieSource: String, CaseIterable, Codable, Sendable {
  case none
  case chrome
  case safari
  case firefox
}

public final class BrowserCookieSourceStore: @unchecked Sendable {
  private let lock = NSLock()
  private var storedSource: BrowserCookieSource
  private var storedUsesChromeYouTubeSession: Bool

  public init(source: BrowserCookieSource = .none, usesChromeYouTubeSession: Bool = false) {
    storedSource = source
    storedUsesChromeYouTubeSession = usesChromeYouTubeSession
  }

  public var source: BrowserCookieSource {
    lock.lock()
    defer { lock.unlock() }
    return storedSource
  }

  public var usesChromeYouTubeSession: Bool {
    lock.lock()
    defer { lock.unlock() }
    return storedUsesChromeYouTubeSession
  }

  public func update(_ source: BrowserCookieSource, usesChromeYouTubeSession: Bool) {
    lock.lock()
    storedSource = source
    storedUsesChromeYouTubeSession = usesChromeYouTubeSession
    lock.unlock()
  }
}
