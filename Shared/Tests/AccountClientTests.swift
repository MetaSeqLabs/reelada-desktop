// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest
@testable import ClipRayCore

final class AccountClientTests: XCTestCase {
  func testLoginPostsCredentialsToAccountService() async throws {
    let transport = StubAccountTransport(responses: [.json(AccountTokenResponse(
      accessToken: "access", tokenType: "Bearer", expiresIn: 900, refreshToken: nil
    ), statusCode: 200)])
    let client = AccountClient(baseURL: URL(string: "https://clipray.example")!, transport: transport)

    let response = try await client.login(email: "member@example.com", password: "correct horse battery staple")

    XCTAssertEqual(response.accessToken, "access")
    let requests = await transport.requests()
    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(request.url?.path, "/v1/auth/login")
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(try JSONDecoder().decode(AccountCredentials.self, from: try XCTUnwrap(request.httpBody)).email, "member@example.com")
  }

  func testActivateInstallationPostsBearerCredentialsAndReturnsRefreshToken() async throws {
    let activation = AccountActivationResponse(
      id: "server-installation",
      installationID: "desktop-installation",
      deviceType: "desktop",
      status: "active",
      refreshToken: "refresh-token"
    )
    let transport = StubAccountTransport(responses: [.json(activation, statusCode: 201)])
    let client = AccountClient(baseURL: URL(string: "https://clipray.example")!, transport: transport)

    let response = try await client.activateInstallation(
      accessToken: "access-token",
      request: AccountInstallationActivationRequest(
        installationID: "desktop-installation",
        deviceType: "desktop",
        displayName: "Fixture Mac",
        appVersion: "1.0"
      )
    )

    XCTAssertEqual(response.refreshToken, "refresh-token")
    let requests = await transport.requests()
    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(request.url?.path, "/v1/installations/activate")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-token")
    XCTAssertEqual(request.httpMethod, "POST")
  }

  func testListsOnlyActiveAccountNodeInstallations() async throws {
    let node = AccountNodeInstallation(
      id: "node-server-id",
      displayName: "Studio Node",
      deviceType: "node",
      appVersion: "1.2.3",
      status: "active"
    )
    let transport = StubAccountTransport(responses: [
      .json(AccountNodeDirectoryResponse(items: [
        node,
        AccountNodeInstallation(
          id: "revoked-node",
          displayName: "Old Node",
          deviceType: "node",
          appVersion: "1.0",
          status: "revoked"
        ),
        AccountNodeInstallation(
          id: "desktop-server-id",
          displayName: "Desktop",
          deviceType: "desktop",
          appVersion: "1.0",
          status: "active"
        ),
      ]), statusCode: 200),
    ])
    let client = AccountClient(baseURL: URL(string: "https://clipray.example")!, transport: transport)

    let nodes = try await client.nodeInstallations(accessToken: "account-access")

    XCTAssertEqual(nodes, [node])
    let requests = await transport.requests()
    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(request.url?.path, "/v1/installations")
    XCTAssertEqual(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.query, "device_type=node")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-access")
  }

  func testCreatesPeerTicketForControllerAndSelectedAccountNode() async throws {
    let transport = StubAccountTransport(responses: [
      .json(AccountPeerSessionResponse(ticket: "signed-peer-ticket", expiresIn: 90), statusCode: 201),
    ])
    let client = AccountClient(baseURL: URL(string: "https://clipray.example")!, transport: transport)

    let response = try await client.createPeerSession(
      accessToken: "account-access",
      controllerInstallationID: "desktop-server-id",
      nodeInstallationID: "node-server-id"
    )

    XCTAssertEqual(response.ticket, "signed-peer-ticket")
    XCTAssertEqual(response.expiresIn, 90)
    let requests = await transport.requests()
    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(request.url?.path, "/v1/peer-sessions")
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-access")
    XCTAssertEqual(
      try JSONDecoder().decode(AccountPeerSessionRequest.self, from: try XCTUnwrap(request.httpBody)),
      AccountPeerSessionRequest(
        controllerInstallationID: "desktop-server-id",
        nodeInstallationID: "node-server-id"
      )
    )
  }

}

private actor StubAccountTransport: AccountHTTPTransport {
  private var remainingResponses: [AccountTransportResponse]
  private var recordedRequests: [URLRequest] = []

  init(responses: [AccountTransportResponse]) { remainingResponses = responses }

  func send(_ request: URLRequest) async throws -> AccountTransportResponse {
    recordedRequests.append(request)
    return remainingResponses.removeFirst()
  }

  func requests() -> [URLRequest] { recordedRequests }
}

private extension AccountTransportResponse {
  static func json<T: Encodable>(_ value: T, statusCode: Int) -> Self {
    Self(data: try! JSONEncoder().encode(value), statusCode: statusCode)
  }
}
