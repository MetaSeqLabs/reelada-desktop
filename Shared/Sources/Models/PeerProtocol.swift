// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Compression
import Foundation

/// Errors surfaced before a peer RPC reaches a Node handler.
public enum PeerProtocolError: Error, Equatable, Sendable {
  case unauthorized
  case expired
  case unsupportedProtocol
  case remoteCookieTransferUnavailable
  /// The Node's explicit per-site authorization policy does not permit this
  /// controller session to upload browser credentials.
  case siteAuthorizationPolicyDenied
  case frameTooLarge
}

/// The direct transport carrying a peer RPC frame.
public enum PeerTransportKind: String, Codable, Equatable, Sendable {
  case lan
  case webRTC
  case tcp
  public var isRemote: Bool { self != .lan }
}

/// The compact ES256 JWT issued by the account service for a single direct session. It has no
/// Node address and is never trusted until `ES256PeerSessionTicketVerifier`
/// verifies its signature against the app-bundled public JWK.
public struct PeerSessionTicket: Codable, Equatable, Sendable {
  public let serialized: String

  public init(serialized: String) {
    self.serialized = serialized
  }
}

/// The immutable public verification material embedded while packaging the app.
/// It intentionally represents only an ES256 P-256 public key.
public struct PeerTicketVerificationKey: Codable, Equatable, Sendable {
  public let keyID: String
  public let x: String
  public let y: String
  public let keyType: String
  public let curve: String
  public let algorithm: String
  public let use: String

  private enum CodingKeys: String, CodingKey {
    case keyID = "kid"
    case x, y
    case keyType = "kty"
    case curve = "crv"
    case algorithm = "alg"
    case use
  }

  public init(
    keyID: String,
    x: String,
    y: String,
    keyType: String = "EC",
    curve: String = "P-256",
    algorithm: String = "ES256",
    use: String = "sig"
  ) {
    self.keyID = keyID
    self.x = x
    self.y = y
    self.keyType = keyType
    self.curve = curve
    self.algorithm = algorithm
    self.use = use
  }
}

/// Claims extracted only after ES256 signature verification succeeds.
public struct VerifiedPeerSessionTicket: Equatable, Sendable {
  public let protocolVersion: Int
  public let accountID: String
  public let controllerInstallationID: String
  public let nodeInstallationID: String
  public let nonce: String
  public let expiresAt: Date
  public let allowsBrowserSessionTransfer: Bool

  fileprivate init(
    protocolVersion: Int,
    accountID: String,
    controllerInstallationID: String,
    nodeInstallationID: String,
    nonce: String,
    expiresAt: Date,
    allowsBrowserSessionTransfer: Bool
  ) {
    self.protocolVersion = protocolVersion
    self.accountID = accountID
    self.controllerInstallationID = controllerInstallationID
    self.nodeInstallationID = nodeInstallationID
    self.nonce = nonce
    self.expiresAt = expiresAt
    self.allowsBrowserSessionTransfer = allowsBrowserSessionTransfer
  }
}

public protocol PeerSessionTicketVerifying: Sendable {
  func verify(_ ticket: PeerSessionTicket, now: Date) throws -> VerifiedPeerSessionTicket
}

/// Validates a server-issued compact JWT using the bundled P-256 public JWK.
public struct ES256PeerSessionTicketVerifier: PeerSessionTicketVerifying, Sendable {
  private let keyID: String
  private let publicKey: P256.Signing.PublicKey

  public init(verificationKey: PeerTicketVerificationKey) throws {
    guard verificationKey.keyType == "EC",
          verificationKey.curve == "P-256",
          verificationKey.algorithm == "ES256",
          verificationKey.use == "sig",
          !verificationKey.keyID.isEmpty,
          let x = Data(base64URLEncoded: verificationKey.x), x.count == 32,
          let y = Data(base64URLEncoded: verificationKey.y), y.count == 32 else {
      throw PeerProtocolError.unauthorized
    }
    do {
      publicKey = try P256.Signing.PublicKey(x963Representation: Data([0x04]) + x + y)
    } catch {
      throw PeerProtocolError.unauthorized
    }
    keyID = verificationKey.keyID
  }

  public func verify(_ ticket: PeerSessionTicket, now: Date = .now) throws -> VerifiedPeerSessionTicket {
    let parts = ticket.serialized.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3,
          let headerData = Data(base64URLEncoded: String(parts[0])),
          let claimsData = Data(base64URLEncoded: String(parts[1])),
          let signatureData = Data(base64URLEncoded: String(parts[2])) else {
      throw PeerProtocolError.unauthorized
    }
    let header: Header
    let claims: Claims
    do {
      header = try JSONDecoder().decode(Header.self, from: headerData)
      claims = try JSONDecoder().decode(Claims.self, from: claimsData)
    } catch {
      throw PeerProtocolError.unauthorized
    }
    guard header.algorithm == "ES256", header.keyID == keyID,
          let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signatureData),
          publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)),
          claims.purpose == "peer_session",
          !claims.nonce.isEmpty,
          !claims.accountID.isEmpty,
          !claims.controllerInstallationID.isEmpty,
          !claims.nodeInstallationID.isEmpty else {
      throw PeerProtocolError.unauthorized
    }
    guard Date(timeIntervalSince1970: claims.expiresAt) > now else {
      throw PeerProtocolError.expired
    }
    return VerifiedPeerSessionTicket(
      protocolVersion: claims.protocolVersion ?? PeerRPCEnvelope.currentProtocolVersion,
      accountID: claims.accountID,
      controllerInstallationID: claims.controllerInstallationID,
      nodeInstallationID: claims.nodeInstallationID,
      nonce: claims.nonce,
      expiresAt: Date(timeIntervalSince1970: claims.expiresAt),
      allowsBrowserSessionTransfer: claims.allowsBrowserSessionTransfer ?? false
    )
  }

  private struct Header: Decodable {
    let algorithm: String
    let keyID: String
    enum CodingKeys: String, CodingKey { case algorithm = "alg", keyID = "kid" }
  }

  private struct Claims: Decodable {
    let purpose: String
    let nonce: String
    let accountID: String
    let controllerInstallationID: String
    let nodeInstallationID: String
    let expiresAt: TimeInterval
    let protocolVersion: Int?
    let allowsBrowserSessionTransfer: Bool?
    enum CodingKeys: String, CodingKey {
      case purpose
      case nonce = "jti"
      case accountID = "account_id"
      case controllerInstallationID = "controller_installation_id"
      case nodeInstallationID = "node_installation_id"
      case expiresAt = "exp"
      case protocolVersion = "protocol_version"
      case allowsBrowserSessionTransfer = "browser_session_transfer"
    }
  }
}

private extension Data {
  init?(base64URLEncoded value: String) {
    guard !value.isEmpty,
          value.rangeOfCharacter(from: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_").inverted) == nil else {
      return nil
    }
    let padding = String(repeating: "=", count: (4 - value.count % 4) % 4)
    self.init(base64Encoded: value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + padding)
  }
}

/// Commands that a controller may issue over an authorized direct session.
public enum PeerRPCRequest: Codable, Equatable, Sendable {
  case status
  case siteAuthorizationStatus
  case tasks
  case createTask(CreateNodeTaskRequest)
  case configureTask(taskID: UUID, configuration: NodeTaskConfiguration)
  case taskAction(taskID: UUID, action: NodeTaskActionRequest)
  case createDestination(CreateNodeDestinationRequest)
  case directoryRoots
  case directoryContents(UUID)
  case createDirectory(CreateNodeDirectoryRequest)
  case registerDestination(RegisterNodeDestinationRequest)
  /// Browser credentials are deliberately available only on a user-authorized LAN connection.
  case browserSessionUpload(NodeBrowserSessionPayload)
  /// Native app-owned WebView session with expiry and replay protection.
  case browserSessionEnvelopeUpload(BrowserSessionEnvelope)

  /// Cookie-bearing requests are available only after the user has authorized
  /// a LAN direct session; remote WebRTC is never an eligible transport.
  public var isLANOnly: Bool {
    switch self {
    case .browserSessionUpload, .browserSessionEnvelopeUpload:
      return true
    default:
      return false
    }
  }

  private enum CodingKeys: String, CodingKey { case type, payload, taskID }
  private enum Kind: String, Codable {
    case status, siteAuthorizationStatus, tasks, createTask, configureTask, taskAction, createDestination
    case directoryRoots, directoryContents, createDirectory, registerDestination, browserSessionUpload, browserSessionEnvelopeUpload
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(Kind.self, forKey: .type) {
    case .status: self = .status
    case .siteAuthorizationStatus: self = .siteAuthorizationStatus
    case .tasks: self = .tasks
    case .createTask: self = .createTask(try container.decode(CreateNodeTaskRequest.self, forKey: .payload))
    case .configureTask:
      self = .configureTask(
        taskID: try container.decode(UUID.self, forKey: .taskID),
        configuration: try container.decode(NodeTaskConfiguration.self, forKey: .payload)
      )
    case .taskAction:
      self = .taskAction(
        taskID: try container.decode(UUID.self, forKey: .taskID),
        action: try container.decode(NodeTaskActionRequest.self, forKey: .payload)
      )
    case .createDestination: self = .createDestination(try container.decode(CreateNodeDestinationRequest.self, forKey: .payload))
    case .directoryRoots: self = .directoryRoots
    case .directoryContents: self = .directoryContents(try container.decode(UUID.self, forKey: .payload))
    case .createDirectory: self = .createDirectory(try container.decode(CreateNodeDirectoryRequest.self, forKey: .payload))
    case .registerDestination: self = .registerDestination(try container.decode(RegisterNodeDestinationRequest.self, forKey: .payload))
    case .browserSessionUpload: self = .browserSessionUpload(try container.decode(NodeBrowserSessionPayload.self, forKey: .payload))
    case .browserSessionEnvelopeUpload: self = .browserSessionEnvelopeUpload(try container.decode(BrowserSessionEnvelope.self, forKey: .payload))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .status: try container.encode(Kind.status, forKey: .type)
    case .siteAuthorizationStatus: try container.encode(Kind.siteAuthorizationStatus, forKey: .type)
    case .tasks: try container.encode(Kind.tasks, forKey: .type)
    case let .createTask(request):
      try container.encode(Kind.createTask, forKey: .type)
      try container.encode(request, forKey: .payload)
    case let .configureTask(taskID, configuration):
      try container.encode(Kind.configureTask, forKey: .type)
      try container.encode(taskID, forKey: .taskID)
      try container.encode(configuration, forKey: .payload)
    case let .taskAction(taskID, action):
      try container.encode(Kind.taskAction, forKey: .type)
      try container.encode(taskID, forKey: .taskID)
      try container.encode(action, forKey: .payload)
    case let .createDestination(request):
      try container.encode(Kind.createDestination, forKey: .type)
      try container.encode(request, forKey: .payload)
    case .directoryRoots: try container.encode(Kind.directoryRoots, forKey: .type)
    case let .directoryContents(directoryID):
      try container.encode(Kind.directoryContents, forKey: .type)
      try container.encode(directoryID, forKey: .payload)
    case let .createDirectory(request):
      try container.encode(Kind.createDirectory, forKey: .type)
      try container.encode(request, forKey: .payload)
    case let .registerDestination(request):
      try container.encode(Kind.registerDestination, forKey: .type)
      try container.encode(request, forKey: .payload)
    case let .browserSessionUpload(payload):
      try container.encode(Kind.browserSessionUpload, forKey: .type)
      try container.encode(payload, forKey: .payload)
    case let .browserSessionEnvelopeUpload(envelope):
      try container.encode(Kind.browserSessionEnvelopeUpload, forKey: .type)
      try container.encode(envelope, forKey: .payload)
    }
  }
}

/// Results returned for a request ID on the same direct session.
public enum PeerRPCResponse: Codable, Equatable, Sendable {
  /// A safe, request-scoped authorization failure. It contains only the
  /// non-sensitive site policy/status needed for a controller to render next
  /// steps; cookies, account data, paths, and network details never cross the
  /// peer boundary.
  case siteAuthorizationRequired(NodeSiteAuthorizationStatus)
  case status(NodeStatusResponse)
  case siteAuthorizationStatus([NodeSiteAuthorizationStatus])
  case tasks([NodeTaskSnapshot])
  case task(NodeTaskSnapshot)
  case destination(NodeDestination)
  case directoryListing(NodeDirectoryListing)
  case directoryEntry(NodeDirectoryEntry)
  case acknowledged

  private enum CodingKeys: String, CodingKey { case type, payload }
  private enum Kind: String, Codable { case siteAuthorizationRequired, status, siteAuthorizationStatus, tasks, task, destination, directoryListing, directoryEntry, acknowledged }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(Kind.self, forKey: .type) {
    case .siteAuthorizationRequired: self = .siteAuthorizationRequired(try container.decode(NodeSiteAuthorizationStatus.self, forKey: .payload))
    case .status: self = .status(try container.decode(NodeStatusResponse.self, forKey: .payload))
    case .siteAuthorizationStatus: self = .siteAuthorizationStatus(try container.decode([NodeSiteAuthorizationStatus].self, forKey: .payload))
    case .tasks: self = .tasks(try container.decode([NodeTaskSnapshot].self, forKey: .payload))
    case .task: self = .task(try container.decode(NodeTaskSnapshot.self, forKey: .payload))
    case .destination: self = .destination(try container.decode(NodeDestination.self, forKey: .payload))
    case .directoryListing: self = .directoryListing(try container.decode(NodeDirectoryListing.self, forKey: .payload))
    case .directoryEntry: self = .directoryEntry(try container.decode(NodeDirectoryEntry.self, forKey: .payload))
    case .acknowledged: self = .acknowledged
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case let .siteAuthorizationRequired(status): try container.encode(Kind.siteAuthorizationRequired, forKey: .type); try container.encode(status, forKey: .payload)
    case let .status(value): try container.encode(Kind.status, forKey: .type); try container.encode(value, forKey: .payload)
    case let .siteAuthorizationStatus(value): try container.encode(Kind.siteAuthorizationStatus, forKey: .type); try container.encode(value, forKey: .payload)
    case let .tasks(value): try container.encode(Kind.tasks, forKey: .type); try container.encode(value, forKey: .payload)
    case let .task(value): try container.encode(Kind.task, forKey: .type); try container.encode(value, forKey: .payload)
    case let .destination(value): try container.encode(Kind.destination, forKey: .type); try container.encode(value, forKey: .payload)
    case let .directoryListing(value): try container.encode(Kind.directoryListing, forKey: .type); try container.encode(value, forKey: .payload)
    case let .directoryEntry(value): try container.encode(Kind.directoryEntry, forKey: .type); try container.encode(value, forKey: .payload)
    case .acknowledged: try container.encode(Kind.acknowledged, forKey: .type)
    }
  }
}

/// Unsolicited progress updates associated with their originating request ID.
public enum PeerRPCEvent: Codable, Equatable, Sendable {
  case authorizationRejected
  case taskStatus(NodeTaskSnapshot)
  case taskDeleted(UUID)

  private enum CodingKeys: String, CodingKey { case type, payload }
  private enum Kind: String, Codable { case taskStatus, taskDeleted, authorizationRejected }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(Kind.self, forKey: .type) {
    case .authorizationRejected: self = .authorizationRejected
    case .taskStatus: self = .taskStatus(try container.decode(NodeTaskSnapshot.self, forKey: .payload))
    case .taskDeleted: self = .taskDeleted(try container.decode(UUID.self, forKey: .payload))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .authorizationRejected: try container.encode(Kind.authorizationRejected, forKey: .type)
    case let .taskStatus(value): try container.encode(Kind.taskStatus, forKey: .type); try container.encode(value, forKey: .payload)
    case let .taskDeleted(value): try container.encode(Kind.taskDeleted, forKey: .type); try container.encode(value, forKey: .payload)
    }
  }
}

/// A bounded, versioned direct-peer frame. The payload discriminator is always explicit on the wire.
public struct PeerRPCEnvelope: Codable, Equatable, Sendable {
  public static let currentProtocolVersion = 1
  public static let maximumFrameBytes = 256 * 1024

  public enum Payload: Codable, Equatable, Sendable {
    case request(PeerRPCRequest)
    case response(PeerRPCResponse)
    case event(PeerRPCEvent)

    private enum CodingKeys: String, CodingKey { case type, payload }
    private enum Kind: String, Codable { case request, response, event }

    public init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      switch try container.decode(Kind.self, forKey: .type) {
      case .request: self = .request(try container.decode(PeerRPCRequest.self, forKey: .payload))
      case .response: self = .response(try container.decode(PeerRPCResponse.self, forKey: .payload))
      case .event: self = .event(try container.decode(PeerRPCEvent.self, forKey: .payload))
      }
    }

    public func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case let .request(value): try container.encode(Kind.request, forKey: .type); try container.encode(value, forKey: .payload)
      case let .response(value): try container.encode(Kind.response, forKey: .type); try container.encode(value, forKey: .payload)
      case let .event(value): try container.encode(Kind.event, forKey: .type); try container.encode(value, forKey: .payload)
      }
    }
  }

  public let protocolVersion: Int
  public let requestID: UUID
  public let payload: Payload
  // Optional wire extensions: older peers ignore the request flag and send
  // a full list. An empty removal list still denotes a delta, not a reset.
  public var progressEventsV1: Bool?
  public var taskDeltaV1: Bool?
  public var acceptsCompressedTasksV1: Bool?
  public var removedTaskIDs: [UUID]?

  public init(protocolVersion: Int = Self.currentProtocolVersion, requestID: UUID = UUID(), payload: Payload) {
    self.protocolVersion = protocolVersion
    self.requestID = requestID
    self.payload = payload
  }

  public static func request(_ request: PeerRPCRequest, requestID: UUID = UUID()) throws -> Self {
    try make(request: request, transport: .lan, requestID: requestID)
  }

  public static func remoteRequest(
    _ request: PeerRPCRequest,
    allowBrowserSessionTransfer: Bool = false,
    requestID: UUID = UUID()
  ) throws -> Self {
    try make(
      request: request,
      transport: .webRTC,
      allowBrowserSessionTransfer: allowBrowserSessionTransfer,
      requestID: requestID
    )
  }

  public static func response(_ response: PeerRPCResponse, requestID: UUID) -> Self {
    Self(requestID: requestID, payload: .response(response))
  }

  public static func event(_ event: PeerRPCEvent, requestID: UUID = UUID()) throws -> Self {
    Self(requestID: requestID, payload: .event(event))
  }

  public func encodedData() throws -> Data {
    try validateVersion()
    let data = try JSONEncoder().encode(self)
    guard data.count <= Self.maximumFrameBytes else { throw PeerProtocolError.frameTooLarge }
    return data
  }

  private static let compressedHeader = Data("CRZ1".utf8)

  // Compress only task replies, never credential requests. Keep the same
  // logical frame limit and fall back to JSON for small or legacy replies.
  public func responseData(compress: Bool) throws -> Data {
    let raw = try encodedData()
    guard compress, raw.count > 768 else { return raw }
    switch payload {
    case .response(.tasks), .response(.task): break
    default: return raw
    }
    guard let body = try? (raw as NSData).compressed(using: .zlib),
          body.length + Self.compressedHeader.count < raw.count else { return raw }
    return Self.compressedHeader + (body as Data)
  }

  public static func decode(_ data: Data) throws -> Self {
    guard data.count <= Self.maximumFrameBytes else { throw PeerProtocolError.frameTooLarge }
    let compressed = data.starts(with: compressedHeader)
    var json = data
    if compressed {
      guard data.count > compressedHeader.count else { throw PeerProtocolError.unsupportedProtocol }
      var output = [UInt8](repeating: 0, count: maximumFrameBytes + 1)
      let size = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
        compression_decode_buffer(&output, maximumFrameBytes + 1,
          bytes.bindMemory(to: UInt8.self).baseAddress! + compressedHeader.count,
          data.count - compressedHeader.count, nil, COMPRESSION_ZLIB)
      }
      guard size > 0, size <= maximumFrameBytes else { throw PeerProtocolError.frameTooLarge }
      json = Data(output.prefix(size))
    }
    let envelope = try JSONDecoder().decode(Self.self, from: json)
    if compressed {
      switch envelope.payload {
      case .response(.tasks), .response(.task): break
      default: throw PeerProtocolError.unsupportedProtocol
      }
    }
    try envelope.validateVersion()
    return envelope
  }

  /// Decode and validate a received frame before passing it to an RPC handler.
  public static func receive(
    _ data: Data,
    transport: PeerTransportKind,
    allowBrowserSessionTransfer: Bool = false
  ) throws -> Self {
    let envelope = try decode(data)
    if transport.isRemote,
       case let .request(request) = envelope.payload,
       request.isLANOnly && !allowBrowserSessionTransfer {
      throw PeerProtocolError.remoteCookieTransferUnavailable
    }
    return envelope
  }

  private static func make(
    request: PeerRPCRequest,
    transport: PeerTransportKind,
    allowBrowserSessionTransfer: Bool = false,
    requestID: UUID
  ) throws -> Self {
    if transport.isRemote, request.isLANOnly, !allowBrowserSessionTransfer {
      throw PeerProtocolError.remoteCookieTransferUnavailable
    }
    return Self(requestID: requestID, payload: .request(request))
  }

  private func validateVersion() throws {
    guard protocolVersion == Self.currentProtocolVersion else { throw PeerProtocolError.unsupportedProtocol }
  }
}
