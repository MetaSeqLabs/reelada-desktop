// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore
import Combine
import Foundation
import Security

struct StoredAccountSession: Codable, Equatable, Sendable {
  let installationID: String
  let refreshToken: String
}

struct DesktopPeerSessionAuthorization: Equatable, Sendable {
  let ticket: PeerSessionTicket
  let accessToken: String
  let controllerInstallationID: String
  let allowsBrowserSessionTransfer: Bool

  init(
    ticket: PeerSessionTicket,
    accessToken: String,
    controllerInstallationID: String,
    allowsBrowserSessionTransfer: Bool = false
  ) {
    self.ticket = ticket
    self.accessToken = accessToken
    self.controllerInstallationID = controllerInstallationID
    self.allowsBrowserSessionTransfer = allowsBrowserSessionTransfer
  }
}

@MainActor
protocol DesktopAccountPeerSessionProviding: AnyObject {
  func nodeInstallations() async throws -> [AccountNodeInstallation]
  func createPeerSession(nodeInstallationID: String) async throws -> DesktopPeerSessionAuthorization
}

@MainActor
protocol AccountSessionCredentialStoring: Sendable {
  func load() throws -> StoredAccountSession?
  func save(_ session: StoredAccountSession) throws
  func remove() throws
}

@MainActor
struct KeychainAccountSessionCredentialStore: AccountSessionCredentialStoring {
  private static let service = "org.reelada.community.account"
  private static let account = "session"

  func load() throws -> StoredAccountSession? {
    var query = keychainQuery
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = item as? Data else { throw AccountSessionStoreError.keychain(status) }
    return try JSONDecoder().decode(StoredAccountSession.self, from: data)
  }

  func save(_ session: StoredAccountSession) throws {
    let data = try JSONEncoder().encode(session)
    let updateStatus = SecItemUpdate(keychainQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if updateStatus == errSecSuccess { return }
    guard updateStatus == errSecItemNotFound else { throw AccountSessionStoreError.keychain(updateStatus) }
    var attributes = keychainQuery
    attributes[kSecValueData as String] = data
    attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    let addStatus = SecItemAdd(attributes as CFDictionary, nil)
    guard addStatus == errSecSuccess else { throw AccountSessionStoreError.keychain(addStatus) }
  }

  func remove() throws {
    let status = SecItemDelete(keychainQuery as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw AccountSessionStoreError.keychain(status) }
  }

  private var keychainQuery: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: Self.account]
  }
}

enum AccountSessionStoreError: Error { case keychain(OSStatus) }

@MainActor
final class AccountSessionStore: ObservableObject {
  @Published private(set) var profile: AccountProfile?
  @Published private(set) var isWorking = false
  @Published private(set) var errorMessage: String?
  @Published private(set) var hasRestoredSession = false

  private let service: any AccountServicing
  private let credentialStore: any AccountSessionCredentialStoring
  private let deviceName: String
  private let appVersion: String
  private var accessToken: String?
  private var accessTokenExpiresAt: Date?
  private var serverInstallationID: String?
  private var sessionGeneration: UInt = 0

  init(
    service: any AccountServicing = AccountClient(baseURL: URL(string: "https://account.invalid")!),
    credentialStore: any AccountSessionCredentialStoring = KeychainAccountSessionCredentialStore(),
    deviceName: String = Host.current().localizedName ?? "Reelada Desktop",
    appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
  ) {
    self.service = service
    self.credentialStore = credentialStore
    self.deviceName = deviceName
    self.appVersion = appVersion
  }

  func restoreSession() async {
    guard !isWorking else { return }
    let generation = beginSessionOperation()
    guard let stored = try? credentialStore.load() else {
      hasRestoredSession = true
      return
    }
    isWorking = true
    defer {
      if generation == sessionGeneration {
        isWorking = false
        hasRestoredSession = true
      }
    }
    do {
      let token: AccountTokenResponse
      do {
        token = try await service.refresh(refreshToken: stored.refreshToken)
      } catch AccountClientError.unexpectedStatus(401) {
        try requireCurrentSession(generation)
        try credentialStore.remove()
        throw AccountClientError.unexpectedStatus(401)
      }
      try requireCurrentSession(generation)
      // Refresh rotates the credential before profile and activation can fail.
      if let refreshed = token.refreshToken {
        try credentialStore.save(.init(installationID: stored.installationID,
          refreshToken: refreshed))
      }
      let profile = try await service.profile(accessToken: token.accessToken)
      try requireCurrentSession(generation)
      let activation = try await service.activateInstallation(
        accessToken: token.accessToken,
        request: .init(
          installationID: stored.installationID,
          deviceType: "desktop",
          displayName: deviceName,
          appVersion: appVersion
        )
      )
      try requireCurrentSession(generation)
      try credentialStore.save(.init(
        installationID: activation.installationID,
        refreshToken: activation.refreshToken
      ))
      self.profile = profile
      accessToken = token.accessToken
      accessTokenExpiresAt = Date().addingTimeInterval(TimeInterval(token.expiresIn))
      serverInstallationID = activation.id
      errorMessage = nil
    } catch {
      guard generation == sessionGeneration,
            !Task.isCancelled,
            !(error is CancellationError) else { return }
      clearMemorySession()
      errorMessage = (error as? AccountClientError) == .unexpectedStatus(401)
        ? "Account session expired. Please sign in again."
        : (Locale.preferredLanguages.first?.hasPrefix("zh") == true
          ? "暂时无法恢复登录，请检查网络后重新打开 Reelada。"
          : "Unable to restore session. Check your connection and reopen Reelada.")
    }
  }

  func signIn(email: String, password: String) async {
    guard !isWorking else { return }
    let generation = beginSessionOperation()
    isWorking = true
    defer {
      if generation == sessionGeneration {
        isWorking = false
      }
    }
    do {
      let token = try await service.login(email: email, password: password)
      try requireCurrentSession(generation)
      let profile = try await service.profile(accessToken: token.accessToken)
      try requireCurrentSession(generation)
      let stored = try? credentialStore.load()
      let installationID = stored?.installationID ?? UUID().uuidString
      let activation = try await service.activateInstallation(
        accessToken: token.accessToken,
        request: .init(installationID: installationID, deviceType: "desktop", displayName: deviceName, appVersion: appVersion)
      )
      try requireCurrentSession(generation)
      try credentialStore.save(.init(
        installationID: activation.installationID,
        refreshToken: activation.refreshToken
      ))
      self.profile = profile
      accessToken = token.accessToken
      accessTokenExpiresAt = Date().addingTimeInterval(TimeInterval(token.expiresIn))
      serverInstallationID = activation.id
      errorMessage = nil
      hasRestoredSession = true
    } catch {
      guard generation == sessionGeneration,
            !Task.isCancelled,
            !(error is CancellationError) else { return }
      try? credentialStore.remove()
      clearMemorySession()
      errorMessage = "Unable to sign in. Check your email, password, and connection."
      hasRestoredSession = true
    }
  }

  func signOut() {
    sessionGeneration &+= 1
    isWorking = false
    try? credentialStore.remove()
    clearMemorySession()
    errorMessage = nil
    hasRestoredSession = true
  }

  func nodeInstallations() async throws -> [AccountNodeInstallation] {
    let generation = sessionGeneration
    try requireCurrentSession(generation)
    let accessToken = try await validAccessToken(expectedGeneration: generation)
    try requireCurrentSession(generation)
    let nodes = try await service.nodeInstallations(accessToken: accessToken)
    try requireCurrentSession(generation)
    return nodes
  }

  func createPeerSession(nodeInstallationID: String) async throws -> DesktopPeerSessionAuthorization {
    let generation = sessionGeneration
    try requireCurrentSession(generation)
    guard let serverInstallationID else { throw PeerProtocolError.unauthorized }
    let accessToken = try await validAccessToken(expectedGeneration: generation)
    try requireCurrentSession(generation)
    let response = try await service.createPeerSession(
      accessToken: accessToken,
      controllerInstallationID: serverInstallationID,
      nodeInstallationID: nodeInstallationID,
      allowBrowserSessionTransfer: true
    )
    try requireCurrentSession(generation)
    guard !response.ticket.isEmpty else { throw AccountClientError.invalidResponse }
    return DesktopPeerSessionAuthorization(
      ticket: PeerSessionTicket(serialized: response.ticket),
      accessToken: accessToken,
      controllerInstallationID: serverInstallationID,
      allowsBrowserSessionTransfer: response.allowsBrowserSessionTransfer
    )
  }

  private func validAccessToken(expectedGeneration generation: UInt, now: Date = .now) async throws -> String {
    try requireCurrentSession(generation)
    if let accessToken, let accessTokenExpiresAt,
       accessTokenExpiresAt.timeIntervalSince(now) > 30 {
      return accessToken
    }
    guard let stored = try credentialStore.load() else {
      throw PeerProtocolError.unauthorized
    }
    let token = try await service.refresh(refreshToken: stored.refreshToken)
    try requireCurrentSession(generation)
    try credentialStore.save(.init(
      installationID: stored.installationID,
      refreshToken: token.refreshToken ?? stored.refreshToken
    ))
    accessToken = token.accessToken
    accessTokenExpiresAt = now.addingTimeInterval(TimeInterval(token.expiresIn))
    return token.accessToken
  }

  private func beginSessionOperation() -> UInt {
    sessionGeneration &+= 1
    return sessionGeneration
  }

  private func requireCurrentSession(_ generation: UInt) throws {
    guard generation == sessionGeneration else { throw CancellationError() }
    try Task.checkCancellation()
  }

  private func clearMemorySession() {
    profile = nil
    accessToken = nil
    accessTokenExpiresAt = nil
    serverInstallationID = nil
  }
}

extension AccountSessionStore: DesktopAccountPeerSessionProviding {}
