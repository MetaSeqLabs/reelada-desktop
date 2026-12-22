// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SwiftUI
import WebKit
import ClipRayCore

/// App-owned browser session for remote Node transfers. This deliberately
/// uses a ClipRay-owned WKWebView data store instead of reading Chrome/Safari.
@MainActor
final class MacOSWebSessionProvider: NSObject, ObservableObject, BrowserSessionProviding, WKNavigationDelegate {
  let webView: WKWebView
  @Published private(set) var isReady = false
  @Published private(set) var lastCookieCount = 0

  private let cookieStore: WKHTTPCookieStore

  override init() {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .default()
    let webView = WKWebView(frame: .zero, configuration: configuration)
    self.webView = webView
    self.cookieStore = configuration.websiteDataStore.httpCookieStore
    super.init()
    webView.navigationDelegate = self
  }

  func openLoginPage(for url: URL = URL(string: "https://www.youtube.com/")!) {
    webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy))
  }

  func snapshot(domains: Set<String>, now: Date = .now) async throws -> BrowserSessionSnapshot {
    let cookies = await allCookies()
    let values = cookies.compactMap(Self.convert)
    let filteredValues = Self.filter(values, to: domains)
    guard !filteredValues.isEmpty else { throw BrowserSessionProviderError.emptySnapshot }
    let filtered = try BrowserSessionSnapshot(cookies: filteredValues, source: "clipray-webview", capturedAt: now)
    lastCookieCount = filtered.cookies.count
    return filtered
  }

  /// Filter before constructing the validated snapshot. Google sign-in leaves
  /// cookies on several unrelated Google domains; those must never reach the
  /// Node payload validator when the task targets YouTube.
  static func filter(_ cookies: [NodeBrowserSessionCookie], to domains: Set<String>) -> [NodeBrowserSessionCookie] {
    let normalized = Set(domains.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
    return cookies.filter { cookie in
      let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
      return normalized.contains { domain == $0 || domain.hasSuffix(".\($0)") }
    }
  }

  func clearSession() async {
    let cookies = await allCookies()
    for cookie in cookies {
      await cookieStore.deleteCookie(cookie)
    }
    lastCookieCount = 0
    isReady = false
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    isReady = true
  }

  private func allCookies() async -> [HTTPCookie] {
    await withCheckedContinuation { continuation in
      cookieStore.getAllCookies { cookies in continuation.resume(returning: cookies) }
    }
  }

  private static func convert(_ cookie: HTTPCookie) -> NodeBrowserSessionCookie? {
    guard let properties = cookie.properties,
          let domain = properties[.domain] as? String,
          let name = properties[.name] as? String,
          let value = properties[.value] as? String else { return nil }
    let path = properties[.path] as? String ?? "/"
    let secure = (properties[.secure] as? String)?.lowercased() == "true"
    let expiry = (properties[.expires] as? Date)?.timeIntervalSince1970
    return NodeBrowserSessionCookie(
      domain: domain,
      name: name,
      value: value,
      path: path,
      secure: secure,
      expirationDate: expiry
    )
  }
}

struct MacOSWebView: NSViewRepresentable {
  let webView: WKWebView

  func makeNSView(context: Context) -> WKWebView { webView }
  func updateNSView(_ nsView: WKWebView, context: Context) {}
}
