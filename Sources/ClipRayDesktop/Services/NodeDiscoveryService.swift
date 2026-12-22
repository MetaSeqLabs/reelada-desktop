// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore
import Foundation
import Network
import Observation

enum NodeEndpointError: Error, Equatable {
  case unsupportedScheme
  case missingHost
  case missingPort
  case credentialsNotAllowed
  case invalidPath
  case publicHost
}

/// A manually entered or Bonjour-resolved Node base URL. The initializer
/// constrains direct connections to the local network before any request is
/// attempted.
struct NodeEndpoint: Codable, Equatable, Hashable, Sendable {
  let url: URL

  init(validating url: URL) throws {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      throw NodeEndpointError.missingHost
    }
    guard let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
      throw NodeEndpointError.unsupportedScheme
    }
    guard let suppliedHost = components.host, !suppliedHost.isEmpty else {
      throw NodeEndpointError.missingHost
    }
    guard components.port != nil else { throw NodeEndpointError.missingPort }
    guard components.user == nil, components.password == nil else {
      throw NodeEndpointError.credentialsNotAllowed
    }
    guard (components.path.isEmpty || components.path == "/"), components.query == nil, components.fragment == nil else {
      throw NodeEndpointError.invalidPath
    }

    let host = suppliedHost.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
    guard Self.isLocalHost(host) else { throw NodeEndpointError.publicHost }

    components.scheme = scheme
    components.host = host
    components.path = ""
    self.url = components.url ?? url
  }

  private static func isLocalHost(_ host: String) -> Bool {
    if host == "localhost" || host.hasSuffix(".local") {
      return true
    }

    let octets = host.split(separator: ".", omittingEmptySubsequences: false)
    guard octets.count == 4, let first = UInt8(octets[0]), let second = UInt8(octets[1]),
          UInt8(octets[2]) != nil, UInt8(octets[3]) != nil else {
      return false
    }
    return first == 10
      || first == 127
      || (first == 172 && (16...31).contains(second))
      || (first == 192 && second == 168)
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    try self.init(validating: container.decode(URL.self))
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(url)
  }
}

struct DiscoveredNode: Identifiable, Equatable, Sendable {
  let installationID: String
  let endpoint: NodeEndpoint
  let name: String
  let serviceName: String
  let domain: String
  let serverName: String

  var id: String { installationID }
}

struct NodeDiscoveryRegistry {
  private var activeNodeInstallationIDs: Set<String>
  private var nodesByServiceKey: [String: DiscoveredNode] = [:]

  init(activeNodeInstallationIDs: Set<String> = []) {
    self.activeNodeInstallationIDs = activeNodeInstallationIDs
  }

  var nodes: [DiscoveredNode] {
    nodesByServiceKey.values.filter {
      activeNodeInstallationIDs.contains($0.installationID)
    }.sorted {
      $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
  }

  func contains(serviceKey: String) -> Bool {
    nodesByServiceKey[serviceKey] != nil
  }

  mutating func resolve(_ node: DiscoveredNode, forServiceKey serviceKey: String) {
    nodesByServiceKey[serviceKey] = node
  }

  mutating func updateActiveNodeInstallationIDs(_ installationIDs: Set<String>) {
    activeNodeInstallationIDs = installationIDs
  }

  mutating func reconcile(availableServiceKeys: Set<String>) {
    nodesByServiceKey = nodesByServiceKey.filter { availableServiceKeys.contains($0.key) }
  }

  mutating func remove(serviceKey: String) {
    nodesByServiceKey[serviceKey] = nil
  }

  mutating func removeAll() {
    nodesByServiceKey.removeAll(keepingCapacity: false)
  }
}

/// Owns both retention and identity mapping for in-flight Bonjour resolutions.
/// A callback is accepted only while that exact resolver remains active for
/// its service key, preventing a cancelled resolver from re-adding a stale
/// Node after its service disappeared.
struct NodeDiscoveryResolverRegistry {
  private var resolversByServiceKey: [String: NetService] = [:]
  private var serviceKeysByObjectID: [ObjectIdentifier: String] = [:]

  func isResolving(serviceKey: String) -> Bool {
    resolversByServiceKey[serviceKey] != nil
  }

  var serviceKeys: [String] {
    Array(resolversByServiceKey.keys)
  }

  mutating func begin(resolving service: NetService, serviceKey: String) {
    cancel(serviceKey: serviceKey)
    resolversByServiceKey[serviceKey] = service
    serviceKeysByObjectID[ObjectIdentifier(service)] = serviceKey
  }

  mutating func cancel(serviceKey: String) {
    guard let service = resolversByServiceKey.removeValue(forKey: serviceKey) else { return }
    serviceKeysByObjectID[ObjectIdentifier(service)] = nil
    service.stop()
  }

  mutating func cancelAll() {
    for serviceKey in serviceKeys {
      cancel(serviceKey: serviceKey)
    }
  }

  mutating func completeCallback(from service: NetService) -> String? {
    let objectID = ObjectIdentifier(service)
    guard let serviceKey = serviceKeysByObjectID[objectID],
          resolversByServiceKey[serviceKey] === service else {
      return nil
    }
    serviceKeysByObjectID[objectID] = nil
    resolversByServiceKey[serviceKey] = nil
    return serviceKey
  }
}

@MainActor
@Observable
final class NodeDiscoveryService: NSObject, @preconcurrency NetServiceDelegate {
  private(set) var nodes: [DiscoveredNode] = []

  @ObservationIgnored private var browser: NWBrowser?
  @ObservationIgnored private var resolvers = NodeDiscoveryResolverRegistry()
  @ObservationIgnored private var registry = NodeDiscoveryRegistry()

  func start() {
    guard browser == nil else { return }

    let browser = NWBrowser(for: .bonjour(type: "_clipray-node._tcp", domain: nil), using: .tcp)
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      Task { @MainActor [weak self] in
        self?.updateServices(from: results)
      }
    }
    browser.stateUpdateHandler = { [weak self] state in
      guard case .failed = state else { return }
      Task { @MainActor [weak self] in
        self?.stop()
      }
    }
    self.browser = browser
    browser.start(queue: .main)
  }

  func stop() {
    browser?.cancel()
    browser = nil
    resolvers.cancelAll()
    registry.removeAll()
    nodes = []
  }

  func updateActiveAccountNodes(_ accountNodes: [AccountNodeInstallation]) {
    registry.updateActiveNodeInstallationIDs(Set(accountNodes.map(\.id)))
    nodes = registry.nodes
  }

  func node(installationID: String) -> DiscoveredNode? {
    nodes.first { $0.installationID == installationID }
  }

  /// Bonjour resolution can finish just after the account installation list
  /// arrives. Give the resolver a short head start so the first connection
  /// attempt does not incorrectly fall through to the slow remote path.
  func waitForNode(installationID: String, timeout: TimeInterval = 3.0) async -> DiscoveredNode? {
    if let resolved = node(installationID: installationID) { return resolved }
    let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, timeout) * 1_000_000_000)
    while DispatchTime.now().uptimeNanoseconds < deadline {
      try? await Task.sleep(nanoseconds: 50_000_000)
      if let resolved = node(installationID: installationID) { return resolved }
    }
    return node(installationID: installationID)
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    guard let key = resolvers.completeCallback(from: sender),
          let hostName = sender.hostName,
          sender.port > 0,
          let txtRecordData = sender.txtRecordData() else {
      return
    }
    let txtRecord = NetService.dictionary(fromTXTRecord: txtRecordData)
    guard let idData = txtRecord["id"],
          let installationID = String(data: idData, encoding: .utf8),
          !installationID.isEmpty,
          let apiData = txtRecord["api"],
          String(data: apiData, encoding: .utf8) == "peer-v1" else {
      registry.remove(serviceKey: key)
      nodes = registry.nodes
      return
    }
    let host = hostName.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    var components = URLComponents()
    components.scheme = "https"
    components.host = host
    components.port = sender.port
    guard let url = components.url, let endpoint = try? NodeEndpoint(validating: url) else { return }

    let advertisedName = txtRecord["name"].flatMap { String(data: $0, encoding: .utf8) }
    registry.resolve(
      DiscoveredNode(
        installationID: installationID,
        endpoint: endpoint,
        name: advertisedName?.isEmpty == false ? advertisedName! : sender.name,
        serviceName: sender.name,
        domain: sender.domain,
        serverName: host
      ),
      forServiceKey: key
    )
    nodes = registry.nodes
  }

  func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
    guard let key = resolvers.completeCallback(from: sender) else { return }
    registry.remove(serviceKey: key)
    nodes = registry.nodes
  }

  private func updateServices(from results: Set<NWBrowser.Result>) {
    let serviceEndpoints = results.compactMap { result -> (String, String, String)? in
      guard case let .service(name, type, domain, _) = result.endpoint else { return nil }
      return (name, type, domain)
    }
    let availableKeys = Set(serviceEndpoints.map(Self.serviceKey))
    registry.reconcile(availableServiceKeys: availableKeys)
    nodes = registry.nodes
    for serviceKey in resolvers.serviceKeys where !availableKeys.contains(serviceKey) {
      resolvers.cancel(serviceKey: serviceKey)
    }
    for service in serviceEndpoints {
      let key = Self.serviceKey(service)
      guard !resolvers.isResolving(serviceKey: key), !registry.contains(serviceKey: key) else { continue }
      let type = service.1.hasSuffix(".") ? service.1 : "\(service.1)."
      let resolver = NetService(domain: service.2, type: type, name: service.0)
      resolver.delegate = self
      resolvers.begin(resolving: resolver, serviceKey: key)
      resolver.resolve(withTimeout: 10)
    }
  }

  private static func serviceKey(_ service: (String, String, String)) -> String {
    "\(service.0)|\(service.1)|\(service.2)"
  }
}
