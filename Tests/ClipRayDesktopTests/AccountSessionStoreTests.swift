// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore
import XCTest
@testable import ClipRayDesktop

@MainActor
final class AccountSessionStoreTests: XCTestCase {
  func testRestoreFailureCredentialLifecycle() async {
    for (failure, expected) in [("offline", "original"), ("rejected", nil), ("profile", "rotated-token")] {
      let credentials = MemoryAccountSessionCredentials()
      credentials.saved = StoredAccountSession(installationID: "device", refreshToken: "original")
      let store = AccountSessionStore(service: StubAccountService(failure: failure), credentialStore: credentials,
        deviceName: "Mac", appVersion: "1")
      await store.restoreSession()
      XCTAssertEqual(credentials.saved?.refreshToken, expected)
      XCTAssertNil(store.profile)
    }
  }

  func testRestoreWithoutCredentialsCompletesAndRequiresSignIn() async {
    let store = AccountSessionStore(
      service: StubAccountService(),
      credentialStore: MemoryAccountSessionCredentials(),
      deviceName: "Fixture Mac",
      appVersion: "1.0"
    )

    await store.restoreSession()

    XCTAssertTrue(store.hasRestoredSession)
    XCTAssertNil(store.profile)
  }

  func testSignInActivatesDesktopAndPersistsOnlyRefreshCredential() async throws {
    let service = StubAccountService()
    let credentials = MemoryAccountSessionCredentials()
    let store = AccountSessionStore(
      service: service,
      credentialStore: credentials,
      deviceName: "Fixture Mac",
      appVersion: "1.0"
    )

    await store.signIn(email: "member@example.com", password: "Valid!A1")

    XCTAssertEqual(store.profile?.email, "member@example.com")
    XCTAssertEqual(credentials.saved?.refreshToken, "device-refresh-token")
    let deviceType = await service.activatedDeviceType()
    XCTAssertEqual(deviceType, "desktop")
  }

  func testSignOutWhileRestoreRefreshIsSuspendedCannotRestoreOrSaveSession() async {
    let service = SuspendedAccountService(suspending: .refresh)
    let credentials = MemoryAccountSessionCredentials()
    credentials.saved = StoredAccountSession(
      installationID: "desktop-local-id",
      refreshToken: "stored-refresh"
    )
    let store = AccountSessionStore(
      service: service,
      credentialStore: credentials,
      deviceName: "Fixture Mac",
      appVersion: "1.0"
    )
    let restoration = Task { await store.restoreSession() }
    await service.waitUntilSuspended()

    store.signOut()
    await service.resume()
    await restoration.value

    XCTAssertNil(store.profile)
    XCTAssertNil(credentials.saved)
    let profileRequestCount = await service.profileRequestCount
    let activationRequestCount = await service.activationRequestCount
    XCTAssertEqual(profileRequestCount, 0)
    XCTAssertEqual(activationRequestCount, 0)
  }

  func testSignOutWhileActivationIsSuspendedCannotPersistSignedInSession() async {
    let service = SuspendedAccountService(suspending: .activation)
    let credentials = MemoryAccountSessionCredentials()
    let store = AccountSessionStore(
      service: service,
      credentialStore: credentials,
      deviceName: "Fixture Mac",
      appVersion: "1.0"
    )
    let signIn = Task { await store.signIn(email: "member@example.com", password: "Valid!A1") }
    await service.waitUntilSuspended()

    store.signOut()
    await service.resume()
    await signIn.value

    XCTAssertNil(store.profile)
    XCTAssertNil(credentials.saved)
  }

  func testSignOutWhileTokenRefreshIsSuspendedCannotIssuePeerTicket() async throws {
    let service = SuspendedAccountService()
    let credentials = MemoryAccountSessionCredentials()
    let store = AccountSessionStore(
      service: service,
      credentialStore: credentials,
      deviceName: "Fixture Mac",
      appVersion: "1.0"
    )
    await store.signIn(email: "member@example.com", password: "Valid!A1")
    await service.suspendNext(.refresh)
    let ticket = Task {
      try await store.createPeerSession(nodeInstallationID: "node-server-id")
    }
    await service.waitUntilSuspended()

    store.signOut()
    await service.resume()

    do {
      _ = try await ticket.value
      XCTFail("A signed-out session must not issue a peer ticket.")
    } catch {
      XCTAssertTrue(error is CancellationError || error as? PeerProtocolError == .unauthorized)
    }
    XCTAssertNil(credentials.saved)
    let peerSessionRequestCount = await service.peerSessionRequestCount
    XCTAssertEqual(peerSessionRequestCount, 0)
  }

  func testSignOutWhilePeerTicketResponseIsSuspendedCannotReturnAuthorization() async {
    let service = SuspendedAccountService()
    let credentials = MemoryAccountSessionCredentials()
    let store = AccountSessionStore(
      service: service,
      credentialStore: credentials,
      deviceName: "Fixture Mac",
      appVersion: "1.0"
    )
    await store.signIn(email: "member@example.com", password: "Valid!A1")
    await service.suspendNext(.peerSession)
    let ticket = Task {
      try await store.createPeerSession(nodeInstallationID: "node-server-id")
    }
    await service.waitUntilSuspended()

    store.signOut()
    await service.resume()

    do {
      _ = try await ticket.value
      XCTFail("A ticket response completed after sign-out must be discarded.")
    } catch {
      XCTAssertTrue(error is CancellationError || error as? PeerProtocolError == .unauthorized)
    }
    XCTAssertNil(credentials.saved)
  }
}

private actor StubAccountService: AccountServicing {
  let failure: String
  init(failure: String = "") { self.failure = failure }
  private var activated: AccountInstallationActivationRequest?

  func login(email: String, password: String) async throws -> AccountTokenResponse {
    AccountTokenResponse(accessToken: "access-token", tokenType: "Bearer", expiresIn: 900, refreshToken: nil)
  }

  func activateInstallation(accessToken: String, request: AccountInstallationActivationRequest) async throws -> AccountActivationResponse {
    activated = request
    return AccountActivationResponse(id: "server-id", installationID: request.installationID, deviceType: request.deviceType, status: "active", refreshToken: "device-refresh-token")
  }

  func refresh(refreshToken: String) async throws -> AccountTokenResponse {
    if failure == "offline" { throw URLError(.timedOut) }
    if failure == "rejected" { throw AccountClientError.unexpectedStatus(401) }
    return AccountTokenResponse(accessToken: "refreshed", tokenType: "Bearer", expiresIn: 900, refreshToken: "rotated-token")
  }

  func profile(accessToken: String) async throws -> AccountProfile {
    if failure == "profile" { throw URLError(.timedOut) }
    return AccountProfile(email: "member@example.com", role: "user")
  }

  func activatedDeviceType() -> String? { activated?.deviceType }
}

private actor SuspendedAccountService: AccountServicing {
  enum Operation: Sendable {
    case refresh
    case activation
    case peerSession
  }

  private var suspendedOperation: Operation?
  private var suspensionContinuation: CheckedContinuation<Void, Never>?
  private var suspensionStarted = false
  private(set) var profileRequestCount = 0
  private(set) var activationRequestCount = 0
  private(set) var peerSessionRequestCount = 0

  init(suspending operation: Operation? = nil) {
    suspendedOperation = operation
  }

  func login(email: String, password: String) async throws -> AccountTokenResponse {
    AccountTokenResponse(accessToken: "access-token", tokenType: "Bearer", expiresIn: 0, refreshToken: nil)
  }

  func activateInstallation(
    accessToken: String,
    request: AccountInstallationActivationRequest
  ) async throws -> AccountActivationResponse {
    activationRequestCount += 1
    await suspendIfNeeded(.activation)
    return AccountActivationResponse(
      id: "desktop-server-id",
      installationID: "desktop-local-id",
      deviceType: "desktop",
      status: "active",
      refreshToken: "device-refresh-token"
    )
  }

  func refresh(refreshToken: String) async throws -> AccountTokenResponse {
    await suspendIfNeeded(.refresh)
    return AccountTokenResponse(
      accessToken: "refreshed-access-token",
      tokenType: "Bearer",
      expiresIn: 900,
      refreshToken: "rotated-refresh-token"
    )
  }

  func profile(accessToken: String) async throws -> AccountProfile {
    profileRequestCount += 1
    return AccountProfile(email: "member@example.com", role: "user")
  }

  func createPeerSession(
    accessToken: String,
    controllerInstallationID: String,
    nodeInstallationID: String
  ) async throws -> AccountPeerSessionResponse {
    peerSessionRequestCount += 1
    await suspendIfNeeded(.peerSession)
    return AccountPeerSessionResponse(ticket: "signed-ticket", expiresIn: 90)
  }

  func suspendNext(_ operation: Operation) {
    suspendedOperation = operation
    suspensionStarted = false
  }

  func waitUntilSuspended() async {
    while !suspensionStarted {
      await Task.yield()
    }
  }

  func resume() {
    suspendedOperation = nil
    suspensionContinuation?.resume()
    suspensionContinuation = nil
  }

  private func suspendIfNeeded(_ operation: Operation) async {
    guard suspendedOperation == operation else { return }
    suspensionStarted = true
    await withCheckedContinuation { continuation in
      suspensionContinuation = continuation
    }
  }
}

@MainActor
private final class MemoryAccountSessionCredentials: AccountSessionCredentialStoring {
  var saved: StoredAccountSession?
  func load() throws -> StoredAccountSession? { saved }
  func save(_ session: StoredAccountSession) throws { saved = session }
  func remove() throws { saved = nil }
}
