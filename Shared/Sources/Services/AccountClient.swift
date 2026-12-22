// SPDX-License-Identifier: Apache-2.0
import Foundation

public struct AccountTransportResponse: Sendable {
  public let data: Data
  public let statusCode: Int

  public init(data: Data, statusCode: Int) {
    self.data = data
    self.statusCode = statusCode
  }
}

public protocol AccountHTTPTransport: Sendable {
  func send(_ request: URLRequest) async throws -> AccountTransportResponse
}

public struct URLSessionAccountHTTPTransport: AccountHTTPTransport {
  public init() {}

  public func send(_ request: URLRequest) async throws -> AccountTransportResponse {
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let response = response as? HTTPURLResponse else { throw AccountClientError.invalidResponse }
    return AccountTransportResponse(data: data, statusCode: response.statusCode)
  }
}

public enum AccountClientError: Error, Equatable {
  case invalidResponse
  case unexpectedStatus(Int)
}

public struct AccountCredentials: Codable, Equatable, Sendable {
  public let email: String
  public let password: String
}

public struct AccountTokenResponse: Codable, Equatable, Sendable {
  public let accessToken: String
  public let tokenType: String
  public let expiresIn: Int
  public let refreshToken: String?

  enum CodingKeys: String, CodingKey {
    case accessToken = "access_token"
    case tokenType = "token_type"
    case expiresIn = "expires_in"
    case refreshToken = "refresh_token"
  }

  public init(accessToken: String, tokenType: String, expiresIn: Int, refreshToken: String?) {
    self.accessToken = accessToken
    self.tokenType = tokenType
    self.expiresIn = expiresIn
    self.refreshToken = refreshToken
  }
}

public struct AccountProfile: Codable, Equatable, Sendable {
  public let email: String
  public let role: String

  public init(email: String, role: String) {
    self.email = email
    self.role = role
  }
}

public struct AccountNodeInstallation: Codable, Equatable, Identifiable, Sendable {
  public let id: String
  public let displayName: String
  public let deviceType: String
  public let appVersion: String
  public let status: String

  enum CodingKeys: String, CodingKey {
    case id
    case displayName = "display_name"
    case deviceType = "device_type"
    case appVersion = "app_version"
    case status
  }

  public init(id: String, displayName: String, deviceType: String, appVersion: String, status: String) {
    self.id = id
    self.displayName = displayName
    self.deviceType = deviceType
    self.appVersion = appVersion
    self.status = status
  }
}

public struct AccountNodeDirectoryResponse: Codable, Equatable, Sendable {
  public let items: [AccountNodeInstallation]

  public init(items: [AccountNodeInstallation]) {
    self.items = items
  }
}

public struct AccountPeerSessionRequest: Codable, Equatable, Sendable {
  public let controllerInstallationID: String
  public let nodeInstallationID: String
  public let allowBrowserSessionTransfer: Bool

  enum CodingKeys: String, CodingKey {
    case controllerInstallationID = "controller_installation_id"
    case nodeInstallationID = "node_installation_id"
    case allowBrowserSessionTransfer = "allow_browser_session_transfer"
  }

  public init(
    controllerInstallationID: String,
    nodeInstallationID: String,
    allowBrowserSessionTransfer: Bool = false
  ) {
    self.controllerInstallationID = controllerInstallationID
    self.nodeInstallationID = nodeInstallationID
    self.allowBrowserSessionTransfer = allowBrowserSessionTransfer
  }
}

public struct AccountPeerSessionResponse: Codable, Equatable, Sendable {
  public let ticket: String
  public let expiresIn: Int
  public let allowsBrowserSessionTransfer: Bool

  enum CodingKeys: String, CodingKey {
    case ticket
    case expiresIn = "expires_in"
    case allowsBrowserSessionTransfer = "allows_browser_session_transfer"
  }

  public init(ticket: String, expiresIn: Int, allowsBrowserSessionTransfer: Bool = false) {
    self.ticket = ticket
    self.expiresIn = expiresIn
    self.allowsBrowserSessionTransfer = allowsBrowserSessionTransfer
  }

  /// Older the account service deployments do not return the capability field yet. Treat a
  /// missing field as the safe default so clients can roll forward first.
  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    ticket = try container.decode(String.self, forKey: .ticket)
    expiresIn = try container.decode(Int.self, forKey: .expiresIn)
    allowsBrowserSessionTransfer = try container.decodeIfPresent(Bool.self, forKey: .allowsBrowserSessionTransfer) ?? false
  }
}

public protocol AccountServicing: Sendable {
  func login(email: String, password: String) async throws -> AccountTokenResponse
  func activateInstallation(accessToken: String, request: AccountInstallationActivationRequest) async throws -> AccountActivationResponse
  func refresh(refreshToken: String) async throws -> AccountTokenResponse
  func profile(accessToken: String) async throws -> AccountProfile
  func nodeInstallations(accessToken: String) async throws -> [AccountNodeInstallation]
  func createPeerSession(
    accessToken: String,
    controllerInstallationID: String,
    nodeInstallationID: String
  ) async throws -> AccountPeerSessionResponse
}

public extension AccountServicing {
  func nodeInstallations(accessToken: String) async throws -> [AccountNodeInstallation] {
    throw AccountClientError.invalidResponse
  }

  func createPeerSession(
    accessToken: String,
    controllerInstallationID: String,
    nodeInstallationID: String
  ) async throws -> AccountPeerSessionResponse {
    throw AccountClientError.invalidResponse
  }

  func createPeerSession(
    accessToken: String,
    controllerInstallationID: String,
    nodeInstallationID: String,
    allowBrowserSessionTransfer: Bool
  ) async throws -> AccountPeerSessionResponse {
    try await createPeerSession(
      accessToken: accessToken,
      controllerInstallationID: controllerInstallationID,
      nodeInstallationID: nodeInstallationID
    )
  }
}

public struct AccountInstallationActivationRequest: Codable, Equatable, Sendable {
  public let installationID: String
  public let deviceType: String
  public let displayName: String
  public let appVersion: String

  enum CodingKeys: String, CodingKey {
    case installationID = "installation_id"
    case deviceType = "device_type"
    case displayName = "display_name"
    case appVersion = "app_version"
  }

  public init(installationID: String, deviceType: String, displayName: String, appVersion: String) {
    self.installationID = installationID
    self.deviceType = deviceType
    self.displayName = displayName
    self.appVersion = appVersion
  }
}

public struct AccountActivationResponse: Codable, Equatable, Sendable {
  public let id: String
  public let installationID: String
  public let deviceType: String
  public let status: String
  public let refreshToken: String

  enum CodingKeys: String, CodingKey {
    case id
    case installationID = "installation_id"
    case deviceType = "device_type"
    case status
    case refreshToken = "refresh_token"
  }

  public init(id: String, installationID: String, deviceType: String, status: String, refreshToken: String) {
    self.id = id
    self.installationID = installationID
    self.deviceType = deviceType
    self.status = status
    self.refreshToken = refreshToken
  }
}

public struct AccountRefreshRequest: Codable, Equatable, Sendable {
  public let refreshToken: String

  enum CodingKeys: String, CodingKey { case refreshToken = "refresh_token" }

  public init(refreshToken: String) { self.refreshToken = refreshToken }
}

public struct AccountClient: Sendable {
  private let baseURL: URL
  private let transport: any AccountHTTPTransport

  public init(baseURL: URL, transport: any AccountHTTPTransport = URLSessionAccountHTTPTransport()) {
    self.baseURL = baseURL
    self.transport = transport
  }

  public func login(email: String, password: String) async throws -> AccountTokenResponse {
    let body = try JSONEncoder().encode(AccountCredentials(email: email, password: password))
    let response = try await send(path: "v1/auth/login", method: "POST", body: body, expectedStatus: 200)
    return try JSONDecoder().decode(AccountTokenResponse.self, from: response.data)
  }

  public func activateInstallation(
    accessToken: String,
    request: AccountInstallationActivationRequest
  ) async throws -> AccountActivationResponse {
    let body = try JSONEncoder().encode(request)
    let response = try await send(
      path: "v1/installations/activate",
      method: "POST",
      body: body,
      accessToken: accessToken,
      expectedStatus: 201
    )
    return try JSONDecoder().decode(AccountActivationResponse.self, from: response.data)
  }

  public func refresh(refreshToken: String) async throws -> AccountTokenResponse {
    let body = try JSONEncoder().encode(AccountRefreshRequest(refreshToken: refreshToken))
    let response = try await send(path: "v1/auth/refresh", method: "POST", body: body, expectedStatus: 200)
    return try JSONDecoder().decode(AccountTokenResponse.self, from: response.data)
  }

  public func profile(accessToken: String) async throws -> AccountProfile {
    let response = try await send(path: "v1/me", method: "GET", accessToken: accessToken, expectedStatus: 200)
    return try JSONDecoder().decode(AccountProfile.self, from: response.data)
  }

  public func nodeInstallations(accessToken: String) async throws -> [AccountNodeInstallation] {
    let response = try await send(
      path: "v1/installations",
      queryItems: [URLQueryItem(name: "device_type", value: "node")],
      method: "GET",
      accessToken: accessToken,
      expectedStatus: 200
    )
    return try JSONDecoder().decode(AccountNodeDirectoryResponse.self, from: response.data).items.filter {
      $0.deviceType == "node" && $0.status == "active"
    }
  }

  public func createPeerSession(
    accessToken: String,
    controllerInstallationID: String,
    nodeInstallationID: String
  ) async throws -> AccountPeerSessionResponse {
    try await createPeerSession(
      accessToken: accessToken,
      controllerInstallationID: controllerInstallationID,
      nodeInstallationID: nodeInstallationID,
      allowBrowserSessionTransfer: false
    )
  }

  public func createPeerSession(
    accessToken: String,
    controllerInstallationID: String,
    nodeInstallationID: String,
    allowBrowserSessionTransfer: Bool
  ) async throws -> AccountPeerSessionResponse {
    let body = try JSONEncoder().encode(AccountPeerSessionRequest(
      controllerInstallationID: controllerInstallationID,
      nodeInstallationID: nodeInstallationID,
      allowBrowserSessionTransfer: allowBrowserSessionTransfer
    ))
    let response = try await send(
      path: "v1/peer-sessions",
      method: "POST",
      body: body,
      accessToken: accessToken,
      expectedStatus: 201
    )
    return try JSONDecoder().decode(AccountPeerSessionResponse.self, from: response.data)
  }

  private func send(
    path: String,
    queryItems: [URLQueryItem] = [],
    method: String,
    body: Data? = nil,
    accessToken: String? = nil,
    expectedStatus: Int
  ) async throws -> AccountTransportResponse {
    let endpoint = baseURL.appendingPathComponent(path)
    guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
      throw AccountClientError.invalidResponse
    }
    if !queryItems.isEmpty { components.queryItems = queryItems }
    guard let url = components.url else { throw AccountClientError.invalidResponse }
    var request = URLRequest(url: url)
    request.httpMethod = method
    if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
    if let accessToken { request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization") }
    request.httpBody = body
    let response = try await transport.send(request)
    guard response.statusCode == expectedStatus else { throw AccountClientError.unexpectedStatus(response.statusCode) }
    return response
  }
}

extension AccountClient: AccountServicing {}
