// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import ClipRayDesktop

final class NodeDiscoveryServiceTests: XCTestCase {
  func testManualEndpointRejectsPublicHost() throws {
    XCTAssertThrowsError(try NodeEndpoint(validating: URL(string: "https://8.8.8.8:48123")!)) { error in
      XCTAssertEqual(error as? NodeEndpointError, .publicHost)
    }
  }

  func testManualEndpointAcceptsPrivateAddressWithPort() throws {
    let endpoint = try NodeEndpoint(validating: URL(string: "http://192.168.1.20:48123")!)

    XCTAssertEqual(endpoint.url.absoluteString, "http://192.168.1.20:48123")
  }

  func testManualEndpointAcceptsLocalHostnameWithPort() throws {
    let endpoint = try NodeEndpoint(validating: URL(string: "http://mac-mini.local:48123")!)

    XCTAssertEqual(endpoint.url.host, "mac-mini.local")
  }

  func testDiscoveryRegistryRemovesAResolvedNodeWhenBonjourRemovesItsService() throws {
    let endpoint = try NodeEndpoint(validating: URL(string: "http://192.168.1.20:48123")!)
    var registry = NodeDiscoveryRegistry(activeNodeInstallationIDs: ["node-server-id"])
    registry.resolve(
      DiscoveredNode(
        installationID: "node-server-id",
        endpoint: endpoint,
        name: "Mac mini",
        serviceName: "Mac mini",
        domain: "local.",
        serverName: "mac-mini.local"
      ),
      forServiceKey: "mini|_clipray-node._tcp|local."
    )

    registry.reconcile(availableServiceKeys: [])

    XCTAssertTrue(registry.nodes.isEmpty)
  }

  func testDiscoveryRegistryPublishesOnlyActiveNodesOwnedByTheAccount() throws {
    let endpoint = try NodeEndpoint(validating: URL(string: "https://192.168.1.20:48123")!)
    var registry = NodeDiscoveryRegistry(activeNodeInstallationIDs: ["owned-node"])

    registry.resolve(
      DiscoveredNode(
        installationID: "other-account-node",
        endpoint: endpoint,
        name: "Unknown Node",
        serviceName: "Unknown Node",
        domain: "local.",
        serverName: "unknown.local"
      ),
      forServiceKey: "unknown|_clipray-node._tcp|local."
    )
    registry.resolve(
      DiscoveredNode(
        installationID: "owned-node",
        endpoint: endpoint,
        name: "Owned Node",
        serviceName: "Owned Node",
        domain: "local.",
        serverName: "owned.local"
      ),
      forServiceKey: "owned|_clipray-node._tcp|local."
    )

    XCTAssertEqual(registry.nodes.map(\.installationID), ["owned-node"])

    registry.updateActiveNodeInstallationIDs([])

    XCTAssertTrue(registry.nodes.isEmpty)
  }

  func testAccountDirectoryArrivalFiltersAlreadyResolvedBonjourNodes() throws {
    let endpoint = try NodeEndpoint(validating: URL(string: "https://192.168.1.20:48123")!)
    var registry = NodeDiscoveryRegistry()
    registry.resolve(
      DiscoveredNode(
        installationID: "owned-node",
        endpoint: endpoint,
        name: "Owned Node",
        serviceName: "Owned Node",
        domain: "local.",
        serverName: "owned.local"
      ),
      forServiceKey: "owned|_clipray-node._tcp|local."
    )
    registry.resolve(
      DiscoveredNode(
        installationID: "other-node",
        endpoint: endpoint,
        name: "Other Node",
        serviceName: "Other Node",
        domain: "local.",
        serverName: "other.local"
      ),
      forServiceKey: "other|_clipray-node._tcp|local."
    )

    XCTAssertTrue(registry.nodes.isEmpty)

    registry.updateActiveNodeInstallationIDs(["owned-node"])

    XCTAssertEqual(registry.nodes.map(\.installationID), ["owned-node"])
  }

  func testCancelledResolverIgnoresALateResolutionCallback() {
    let resolver = NetService(domain: "local.", type: "_clipray-node._tcp.", name: "Mac mini")
    var resolvers = NodeDiscoveryResolverRegistry()

    resolvers.begin(resolving: resolver, serviceKey: "mini|_clipray-node._tcp|local.")
    resolvers.cancel(serviceKey: "mini|_clipray-node._tcp|local.")

    XCTAssertNil(resolvers.completeCallback(from: resolver))
  }
}
