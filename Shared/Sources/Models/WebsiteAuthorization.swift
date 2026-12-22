// SPDX-License-Identifier: Apache-2.0
import Foundation

public enum NodeLoginBrowser: String, Sendable, CaseIterable {
  case chrome, safari

  public var title: String { self == .chrome ? "Chrome" : "Safari" }
  public var bundleID: String { self == .chrome ? "com.google.Chrome" : "com.apple.Safari" }
  public var source: WebsiteAuthorizationSummary.Source { self == .chrome ? .chrome : .safari }
}

public enum WebsiteSite: String, Codable, CaseIterable, Sendable {
  case google, youtube, instagram, x, pornhub

  public var name: String {
    switch self {
    case .google: "Google"
    case .youtube: "YouTube"
    case .instagram: "Instagram"
    case .x: "X"
    case .pornhub: "Pornhub"
    }
  }

  public var loginURL: URL {
    switch self {
    case .google: URL(string: "https://accounts.google.com/")!
    case .youtube: URL(string: "https://www.youtube.com/signin")!
    case .instagram: URL(string: "https://www.instagram.com/accounts/login/")!
    case .x: URL(string: "https://x.com/i/flow/login")!
    case .pornhub: URL(string: "https://www.pornhub.com/login")!
    }
  }

  public static func match(_ url: URL) -> Self? {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
          url.user == nil, url.password == nil else { return nil }
    func matches(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
    if matches("instagram.com") { return .instagram }
    if matches("youtube.com") || host == "youtu.be" { return .youtube }
    if matches("x.com") || matches("twitter.com") { return .x }
    if matches("pornhub.com") { return .pornhub }
    return nil // Google is a login shortcut, never a media authorization source.
  }

  public var preferenceKey: String { "reelada.\(rawValue).nodeSafari" }
  public var cooldownKey: String { "reelada.\(rawValue).retryAfter" }
  public var allowsOptIn: Bool { self != .google && self != .youtube }

}

public struct WebsiteAuthorizationSummary: Codable, Equatable, Sendable {
  public enum Source: String, Codable, Sendable { case chrome, safari, connected, publicOnly, loginOnly }
  public enum State: String, Codable, Sendable {
    case unchecked, disabled, detected, verified, loginRequired, expired, challenge, limited, unavailable
  }
  public static func youtube(_ legacy: NodeSiteAuthorizationStatus) -> Self {
    let state: State = switch legacy.state {
    case .unknown: .unchecked
    case .ready: .detected
    case .needsBrowserLogin: .loginRequired
    case .expired: .expired
    case .browserUnavailable: .unavailable
    }
    return .init(site: .youtube, source: legacy.policy == .nodeBrowser ? .safari : .connected,
                 state: legacy.verificationRequired == true ? .challenge : state, checkedAt: legacy.checkedAt)
  }

  public func label(chinese zh: Bool) -> String {
    let origin = switch source {
    case .chrome: zh ? "节点 Chrome" : "Node Chrome"
    case .safari: zh ? "节点 Safari" : "Node Safari"
    case .connected: zh ? "连接端会话" : "Client session"
    case .publicOnly: zh ? "公开访问" : "Public only"
    case .loginOnly: zh ? "仅登录入口" : "Sign-in only"
    }
    let status = switch state {
    case .unchecked: zh ? "未确认" : "Unconfirmed"
    case .disabled: zh ? "未启用" : "Disabled"
    case .detected: zh ? "检测到会话，未验证" : "Session detected, unverified"
    case .verified: zh ? "已验证" : "Verified"
    case .loginRequired: zh ? "需登录" : "Sign-in required"
    case .expired: zh ? "已过期" : "Expired"
    case .challenge: zh ? "需人工验证" : "Verification required"
    case .limited: zh ? "请求受限，请稍后重试" : "Rate limited, retry later"
    case .unavailable: zh ? "浏览器不可用" : "Browser unavailable"
    }
    return [site.name, origin, status].joined(separator: " · ")
  }

  public let site: WebsiteSite
  public let source: Source
  public let state: State
  public let checkedAt: Date?
  public let retryAfter: Date?

  public init(site: WebsiteSite, source: Source, state: State, checkedAt: Date? = nil, retryAfter: Date? = nil) {
    self.site = site
    self.source = source
    self.state = state
    self.checkedAt = checkedAt
    self.retryAfter = retryAfter
  }
}
