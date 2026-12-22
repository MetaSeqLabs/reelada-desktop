// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore
import Foundation
import Observation

enum NodeConnectionState: Equatable {
  case local
  case connecting
  case connected
  case disconnected(String)
}

enum NodeConnectionStoreError: Error, Equatable {
  case connectionLost
  case notConnected
  case missingDefaultDestination
  case directConnectionUnavailable
  case nodeBrowserLoginRequired
  case connectedClientSessionUnavailable
  case configurationNotConfirmed
}

extension NodeConnectionStoreError: LocalizedError {
  var errorDescription: String? {
    switch self {
    case .connectionLost:
      return "The connection to the Node was lost."
    case .configurationNotConfirmed:
      return "The Node did not confirm the download settings. Select your settings again before starting."
    case .notConnected:
      return "No Reelada Node is connected."
    case .missingDefaultDestination:
      return "The Node did not provide a default download destination."
    case .directConnectionUnavailable:
      return "A direct connection to this Node is unavailable."
    case .nodeBrowserLoginRequired:
      return "Sign in to YouTube in the Node's system browser before creating this task."
    case .connectedClientSessionUnavailable:
      return "This Node is configured to use the connected device's browser session, but that session is unavailable."
    }
  }
}

typealias NodeTaskOptions = NodeTaskConfiguration

@MainActor
protocol NodePeerTransportBuilding: AnyObject {
  func makeTCPBackup(authorization: DesktopPeerSessionAuthorization) throws -> (any PeerTransporting)?
  func makeLANTransport(for discoveredNode: DiscoveredNode?) -> any PeerTransporting
  func makeWebRTCTransport(authorization: DesktopPeerSessionAuthorization) throws -> any PeerTransporting
}

extension NodePeerTransportBuilding {
  func makeTCPBackup(authorization: DesktopPeerSessionAuthorization) throws -> (any PeerTransporting)? { nil }
}

@MainActor
final class DefaultNodePeerTransportFactory: NodePeerTransportBuilding {
  func makeTCPBackup(authorization: DesktopPeerSessionAuthorization) throws -> (any PeerTransporting)? {
    guard let tcp = ReverseTCPTransport.configured(listener: true) else { return nil }
    let signal = try WebRTCSignalingClient(accountServiceURL: accountServiceURL,
      accessToken: authorization.accessToken, installationID: authorization.controllerInstallationID)
    return TCPBackup(tcp: tcp, signal: signal)
  }
  private let accountServiceURL: URL

  init(accountServiceURL: URL = URL(string: "https://account.invalid")!) {
    self.accountServiceURL = accountServiceURL
  }

  func makeLANTransport(for discoveredNode: DiscoveredNode?) -> any PeerTransporting {
    guard let discoveredNode else { return UnavailableNodePeerTransport(kind: .lan) }
    if let host = discoveredNode.endpoint.url.host,
       let port = discoveredNode.endpoint.url.port,
       let portValue = UInt16(exactly: port) {
      return LANPeerTransport(
        host: host,
        port: portValue,
        serverName: discoveredNode.serverName
      )
    }
    return LANPeerTransport(
      bonjourServiceName: discoveredNode.serviceName,
      domain: discoveredNode.domain,
      serverName: discoveredNode.serverName
    )
  }

  func makeWebRTCTransport(authorization: DesktopPeerSessionAuthorization) throws -> any PeerTransporting {
    throw PeerTransportError.directConnectionUnavailable
  }
}

private actor UnavailableNodePeerTransport: PeerTransporting {
  nonisolated let kind: PeerTransportKind
  nonisolated let events: AsyncStream<PeerTransportEvent>
  private let continuation: AsyncStream<PeerTransportEvent>.Continuation

  init(kind: PeerTransportKind) {
    let stream = AsyncStream<PeerTransportEvent>.makeStream()
    self.kind = kind
    events = stream.stream
    continuation = stream.continuation
  }

  func connect(ticket: PeerSessionTicket) async throws {
    throw PeerTransportError.directConnectionUnavailable
  }

  func send(_ data: Data) async throws {
    throw PeerTransportError.notConnected
  }

  func close(reason: PeerTransportCloseReason) async {
    continuation.yield(.closed(reason))
    continuation.finish()
  }
}

@MainActor
@Observable
final class NodeConnectionStore {
  private struct ConfirmedConfiguration {
    let configuration: NodeTaskConfiguration
    let protectedThroughRefresh: UInt
  }

  private let accountSession: (any DesktopAccountPeerSessionProviding)?
  private let browserSessionProvider: (any BrowserSessionProviding)?
  private let browserSessionBroker = BrowserSessionBroker()
  private let discovery: NodeDiscoveryService
  private let transportFactory: any NodePeerTransportBuilding
  private let pollInterval: Duration
  private let initialSyncTimeout: Duration
  private var client: NodeClient?
  private var winningPath: UUID?
  @ObservationIgnored private var pendingPaths: AsyncStream<PathEvent>.Continuation?
  private let locationDefaults: UserDefaults
  private var hiddenDestinationIDs: Set<UUID> = []
  private var locationKey: String? {
    connectedNodeInstallationID.map { "hiddenNodeLocations.v1." + $0 }
  }
  private var connectedNodeInstallationID: String? {
    didSet {
      let saved = locationKey.flatMap { locationDefaults.stringArray(forKey: $0) } ?? []
      hiddenDestinationIDs = Set(saved.compactMap(UUID.init(uuidString:)))
    }
  }
  private var defaultDestinationID: UUID?
  private var selectedDestinationID: UUID?
  private var smbShareRootURL: URL?
  private(set) var destinations: [NodeDestination] = []
  var readyLocationNodeID: String? {
    selectedNode == nil || destinations.isEmpty ? nil : connectedNodeInstallationID
  }

  var visibleDestinations: [NodeDestination] {
    destinations.filter { !hiddenDestinationIDs.contains($0.id) }
  }

  func setDestinationHidden(_ hidden: Bool, id: UUID) {
    guard let key = locationKey, destinations.contains(where: { $0.id == id }) else { return }
    if hidden { hiddenDestinationIDs.insert(id) } else { hiddenDestinationIDs.remove(id) }
    locationDefaults.set(hiddenDestinationIDs.map(\.uuidString), forKey: key)
    if let selectedDestinationID, hiddenDestinationIDs.contains(selectedDestinationID) {
      self.selectedDestinationID = visibleDestinations.first?.id
    }
  }
  private(set) var siteAuthorizations: [NodeSiteAuthorizationStatus] = []
  private(set) var websiteSummaries: [WebsiteAuthorizationSummary] = []
  private var usesWebsiteCenter = false

  func summary(for url: URL) -> WebsiteAuthorizationSummary? {
    guard let site = WebsiteSite.match(url) else { return nil }
    return websiteSummaries.first { $0.site == site }
  }
  @ObservationIgnored private var pollingTask: Task<Void, Never>?
  @ObservationIgnored private var configurationTasks: [UUID: Task<Void, Never>] = [:]
  @ObservationIgnored private var connectionGeneration: UInt = 0
  private var pendingConfigurations: [UUID: NodeTaskConfiguration] = [:]
  private var configurationRevisions: [UUID: UInt] = [:]
  private var unconfirmedTaskIDs: Set<UUID> = []
  private var confirmedConfigurations: [UUID: ConfirmedConfiguration] = [:]
  private var refreshSequence: UInt = 0
  private var activeRefreshes: Set<UInt> = []
  private var cachedPeerStatus: (value: NodeStatusResponse, expires: ContinuousClock.Instant)?
  private var browserSessionSyncEnabled = false

  private(set) var connectionState: NodeConnectionState
  private(set) var endpoint: NodeEndpoint?
  private(set) var connectionKind: PeerTransportKind?
  private(set) var selectedNode: NodeDescriptor?
  private(set) var tasks: [NodeTaskSnapshot] = []
  var lastErrorMessage: String? {
    guard let lastError else { return nil }
    return (lastError as? LocalizedError)?.errorDescription ?? String(describing: lastError)
  }
  private(set) var lastError: Error?

  /// Safe status for UI and future mobile clients. It intentionally exposes no
  /// cookies, account identity, browser profile, or network information.
  var youtubeAuthorizationStatus: NodeSiteAuthorizationStatus {
    siteAuthorizations.first(where: { $0.site == .youTube })
      ?? NodeSiteAuthorizationStatus(
        site: .youTube,
        policy: .nodeBrowser,
        state: .unknown,
        checkedAt: nil
      )
  }

  init(
    accountSession: (any DesktopAccountPeerSessionProviding)? = nil,
    browserSessionProvider: (any BrowserSessionProviding)? = nil,
    discovery: NodeDiscoveryService = NodeDiscoveryService(),
    transportFactory: any NodePeerTransportBuilding = DefaultNodePeerTransportFactory(),
    pollInterval: Duration = .seconds(1),
    initialSyncTimeout: Duration = .seconds(10),
    locationDefaults: UserDefaults = .standard
  ) {
    self.locationDefaults = locationDefaults
    self.accountSession = accountSession
    self.browserSessionProvider = browserSessionProvider
    self.discovery = discovery
    self.transportFactory = transportFactory
    self.pollInterval = pollInterval
    self.initialSyncTimeout = initialSyncTimeout
    connectionState = .local
  }

  var isRemoteMode: Bool {
    client != nil && connectedNodeInstallationID != nil
  }

  func setBrowserSessionSyncEnabled(_ enabled: Bool) {
    browserSessionSyncEnabled = enabled
  }

  var displayTasks: [DownloadTask] {
    tasks.map(\.displayTask)
  }

  var progressByTaskID: [UUID: Double] {
    Dictionary(uniqueKeysWithValues: tasks.compactMap { snapshot in
      snapshot.progress.map { (snapshot.id, $0) }
    })
  }

  func availableNodes() async throws -> [AccountNodeInstallation] {
    guard let accountSession else { throw PeerProtocolError.unauthorized }
    discovery.start()
    let nodes = try await accountSession.nodeInstallations()
    discovery.updateActiveAccountNodes(nodes)
    return nodes
  }

  func connect(to node: AccountNodeInstallation) async throws {
    guard let accountSession else { throw PeerProtocolError.unauthorized }
    let closingClient = invalidateConnection()
    Task { await closingClient?.close() }
    let attempt = connectionGeneration
    connectionState = .connecting

    var connectedTransport: (any PeerTransporting)?
    do {
      let authorization = try await accountSession.createPeerSession(nodeInstallationID: node.id)
      try requireCurrentConnection(attempt)
      let discoveredNode = WebRTCPeerTransport.publicOnly ? nil : await discovery.waitForNode(installationID: node.id)
      if let lan = try await connectLAN(authorization: authorization, discoveredNode: discoveredNode, expectedGeneration: attempt) {
        connectedTransport = lan
        try await initializePeer(lan, authorization, node.id, discoveredNode, attempt)
      } else {
        try await racePublicPaths(authorization, node.id, attempt)
      }
      lastError = nil
    } catch {
      guard attempt == connectionGeneration else {
        if let connectedTransport {
          await connectedTransport.close(reason: .completed)
        }
        throw CancellationError()
      }
      let presentedError: Error
      if error as? PeerTransportError == .directConnectionUnavailable {
        presentedError = NodeConnectionStoreError.directConnectionUnavailable
      } else {
        presentedError = error
      }
      _ = invalidateConnection()
      connectionState = .disconnected(presentedError.localizedDescription)
      record(error: presentedError)
      if let connectedTransport {
        await connectedTransport.close(reason: .transportFailure)
      }
      throw presentedError
    }
  }

  private func receiveProgress(_ row: NodeTaskSnapshot, generation: UInt) {
    guard generation == connectionGeneration, let current = tasks.first(where: { $0.id == row.id }),
          !current.state.isTerminal else { return }
    replace(row, preservingPendingConfigurationFor: row.id)
  }

  func refresh() async {
    guard isRemoteMode, let current = client, let nodeID = connectedNodeInstallationID,
          pendingPaths == nil else { return }
    let expectedGeneration = connectionGeneration
    do {
      do {
        try await fetchRemoteState(expectedGeneration: expectedGeneration,
          timeout: current.transportKind.isRemote ? initialSyncTimeout : nil)
      } catch let error as URLError where error.code == .timedOut && current.transportKind.isRemote {
        try requireCurrentConnection(expectedGeneration)
        guard client === current, pendingPaths == nil, let accountSession else { return }
        // A silent socket can stay ESTABLISHED. A lost delta reply also makes
        // the old baseline unsafe. Publish only a freshly synchronized peer.
        NSLog("ClipRay public poll timeout; resyncing read-only")
        let auth = try await accountSession.createPeerSession(nodeInstallationID: nodeID)
        try requireCurrentConnection(expectedGeneration)
        guard client === current, pendingPaths == nil else { return }
        try await racePublicPaths(auth, nodeID, expectedGeneration)
        await current.close(reason: .transportFailure)
        try requireCurrentConnection(expectedGeneration)
      }
      lastError = nil
    } catch {
      guard expectedGeneration == connectionGeneration, !Task.isCancelled else { return }
      connectionState = .disconnected(error.localizedDescription)
      record(error: error)
    }
  }

  func startPolling() {
    guard isRemoteMode, pollingTask == nil else { return }
    pollingTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard let self, self.isRemoteMode else { return }
        await self.refresh()
        try? await Task.sleep(for: self.pollInterval)
      }
    }
  }

  func stopPolling() {
    pollingTask?.cancel()
    pollingTask = nil
  }

  func disconnect() {
    let closingClient = invalidateConnection()
    Task { await closingClient?.close() }
  }

  func accountDidSignOut() async {
    let closingClient = invalidateConnection()
    discovery.stop()
    await closingClient?.close(reason: .signedOut)
  }

  @discardableResult
  private func invalidateConnection() -> NodeClient? {
    pendingPaths?.finish()
    pendingPaths = nil
    connectionGeneration &+= 1
    stopPolling()
    let closingClient = client
    configurationTasks.values.forEach { $0.cancel() }
    configurationTasks = [:]
    pendingConfigurations = [:]
    configurationRevisions = [:]
    unconfirmedTaskIDs = []
    confirmedConfigurations = [:]
    activeRefreshes = []
    clearConnectionState()
    return closingClient
  }

  private func clearConnectionState() {
    winningPath = nil
    cachedPeerStatus = nil
    client = nil
    connectedNodeInstallationID = nil
    connectionKind = nil
    defaultDestinationID = nil
    selectedDestinationID = nil
    smbShareRootURL = nil
    destinations = []
    siteAuthorizations = []
    websiteSummaries = []
    usesWebsiteCenter = false
    endpoint = nil
    selectedNode = nil
    tasks = []
    lastError = nil
    connectionState = .local
  }

  private func initializePeer(
    _ transport: any PeerTransporting, _ authorization: DesktopPeerSessionAuthorization,
    _ nodeID: String, _ discovered: DiscoveredNode?, _ generation: UInt
  ) async throws {
    try requireCurrentConnection(generation)
    client = NodeClient(
      transport: transport,
      allowsBrowserSessionTransfer: authorization.allowsBrowserSessionTransfer,
      onProgress: { [weak self] row in await self?.receiveProgress(row, generation: generation) }
    ) { [weak self] reason in
      await self?.handleUnexpectedTransportClose(reason, expectedGeneration: generation)
    }
    connectedNodeInstallationID = nodeID
    connectionKind = transport.kind
    endpoint = discovered?.endpoint
    try await fetchRemoteState(expectedGeneration: generation,
                               timeout: transport.kind.isRemote ? initialSyncTimeout : nil)
    try requireCurrentConnection(generation)
  }

  private func connectLAN(
    authorization: DesktopPeerSessionAuthorization,
    discoveredNode: DiscoveredNode?,
    expectedGeneration: UInt
  ) async throws -> (any PeerTransporting)? {
    try requireCurrentConnection(expectedGeneration)
    // A resolved Bonjour endpoint can still be settling its TCP/TLS path on
    // the first attempt (especially after the Node has just advertised). Retry
    // the already-resolved LAN endpoint once in the same user action before
    // falling back to WebRTC. This removes the historical “first click fails,
    // second click succeeds” race without adding a server relay.
    var lanAttempt = 0
    while !WebRTCPeerTransport.publicOnly {
      let lan = transportFactory.makeLANTransport(for: discoveredNode)
      do {
        try await lan.connect(ticket: authorization.ticket)
        try requireCurrentConnection(expectedGeneration)
        return lan
      } catch PeerTransportError.directConnectionUnavailable {
        await lan.close(reason: .transportFailure)
        try requireCurrentConnection(expectedGeneration)
        guard discoveredNode != nil, lanAttempt == 0 else { break }
        lanAttempt += 1
        try? await Task.sleep(nanoseconds: 150_000_000)
      } catch let error as CancellationError {
        await lan.close(reason: .completed)
        throw error
      } catch {
        throw error
      }
    }

    return nil
  }

  @MainActor private final class PathPool {
    var clients: [UUID: NodeClient] = [:]
  }

  private enum PathEvent: Sendable {
    case hedge
    case ready(UUID, NodeStatusResponse, [NodeTaskSnapshot])
    case failed(UUID, Error)
  }

  // Non-trickle ICE ties each offer to one UDP mapping. Don't let a lossy
  // mapping consume the entire node watchdog before trying another one.
  private func racePublicPaths(
    _ first: DesktopPeerSessionAuthorization, _ nodeID: String, _ generation: UInt
  ) async throws {
    let (events, sink) = AsyncStream<PathEvent>.makeStream()
    pendingPaths = sink
    var workers: [Task<Void, Never>] = []
    let pool = PathPool()
    var pending = Set<UUID>()
    var startedBackup = false
    var remainingTCPRecoveries = 2
    var lastTCPPortConflict: POSIXError?

    @MainActor func launch(renew: Bool, delay: Duration = .zero) {
      let id = UUID()
      pending.insert(id)
      workers.append(Task { @MainActor in
        do {
          if delay > .zero { try await Task.sleep(for: delay) }
          try requireCurrentConnection(generation)
          guard let accountSession = self.accountSession else { throw PeerProtocolError.unauthorized }
          let auth = renew ? try await accountSession.createPeerSession(nodeInstallationID: nodeID) : first
          try requireCurrentConnection(generation)
          guard auth.controllerInstallationID == first.controllerInstallationID else {
            throw PeerTransportError.unauthorized
          }
          let backup = renew ? try transportFactory.makeTCPBackup(authorization: auth) : nil
          let path = try backup ?? transportFactory.makeWebRTCTransport(authorization: auth)
          let candidate = NodeClient(
            transport: path, allowsBrowserSessionTransfer: auth.allowsBrowserSessionTransfer,
            onProgress: { [weak self] row in
              await self?.acceptProgress(row, path: id, generation: generation)
            }
          ) { [weak self] reason in
            await self?.pathClosed(id, generation: generation, reason: reason)
          }
          pool.clients[id] = candidate
          NSLog("ClipRay public opening %@", path.kind.rawValue)
          try await path.connect(ticket: auth.ticket)
          try requireCurrentConnection(generation)
          NSLog("ClipRay public syncing status %@", path.kind.rawValue)
          let status = try await candidate.status(timeout: initialSyncTimeout)
          try requireCurrentConnection(generation)
          NSLog("ClipRay public syncing tasks %@", path.kind.rawValue)
          let snapshots = try await candidate.tasks(timeout: initialSyncTimeout)
          try requireCurrentConnection(generation)
          sink.yield(.ready(id, status, snapshots))
        } catch {
          sink.yield(.failed(id, error))
        }
      })
    }

    defer {
      if generation == connectionGeneration { pendingPaths = nil }
      sink.finish()
      workers.forEach { $0.cancel() }
      let unused = Array(pool.clients.values)
      pool.clients.removeAll()
      for candidate in unused {
        Task { await candidate.close(reason: .completed) }
      }
    }
    launch(renew: false)
    workers.append(Task {
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      sink.yield(.hedge)
    })
    for await next in events {
      try requireCurrentConnection(generation)
      let event: PathEvent
      if case let .ready(id, _, _) = next, pool.clients[id]?.canPublish == false {
        event = .failed(id, PeerTransportError.directConnectionUnavailable)
      } else {
        event = next
      }
      switch event {
      case .hedge:
        if startedBackup { continue }
      case let .failed(id, error):
        guard pending.remove(id) != nil else { continue }
        let wasTCP = pool.clients[id]?.transportKind == .tcp
        if let failed = pool.clients.removeValue(forKey: id) {
          await failed.close(reason: .transportFailure)
          try requireCurrentConnection(generation)
        }
        // A busy listener is local to TCP. Keep a pending WebRTC path alive.
        let busy = wasTCP && (error as? POSIXError)?.code == .EADDRINUSE
        guard busy || (error as? URLError)?.code == .timedOut ||
                (error as? PeerTransportError) == .directConnectionUnavailable else { throw error }
        if startedBackup {
          // Recover only pre-publication reads. A fresh ticket and transport
          // also discard any delta baseline or late replies from the old path.
          if wasTCP && remainingTCPRecoveries > 0 {
            remainingTCPRecoveries -= 1
            NSLog("ClipRay public renewing TCP after transient failure")
            // Allow the previous listener to finish cancelling, off the event loop.
            launch(renew: true, delay: busy ? .milliseconds(remainingTCPRecoveries == 1 ? 200 : 500) : .zero)
            continue
          }
          // Only preserve an exhausted bind conflict while waiting for WebRTC.
          if busy { lastTCPPortConflict = POSIXError(.EADDRINUSE) }
          if pending.isEmpty { throw lastTCPPortConflict ?? error }
          continue
        }
      case let .ready(id, status, snapshots):
        guard let winner = pool.clients.removeValue(forKey: id) else { continue }
        winningPath = id
        client = winner
        connectedNodeInstallationID = nodeID
        connectionKind = winner.transportKind
        NSLog("ClipRay public selected %@", winner.transportKind.rawValue)
        cachedPeerStatus = (status, .now + .seconds(10))
        applyRemoteState(status, snapshots, refreshSequence)
        return
      }
      startedBackup = true
      launch(renew: true)
    }
    throw CancellationError()
  }

  private func acceptProgress(_ row: NodeTaskSnapshot, path: UUID, generation: UInt) {
    guard winningPath == path else { return }
    receiveProgress(row, generation: generation)
  }

  private func pathClosed(_ path: UUID, generation: UInt, reason: PeerTransportCloseReason) {
    guard winningPath == path else { return }
    handleUnexpectedTransportClose(reason, expectedGeneration: generation)
  }

  func enqueue(_ url: URL, options: NodeTaskOptions = NodeTaskOptions()) async throws {
    do {
      if defaultDestinationID == nil {
        try await fetchRemoteState()
      }
      guard let destinationID = selectedDestinationID ?? defaultDestinationID,
            !hiddenDestinationIDs.contains(destinationID) else { throw NodeConnectionStoreError.missingDefaultDestination }
      let client = try activeClient()
      try await prepareAuthorization(for: url, client: client)
      guard !hiddenDestinationIDs.contains(destinationID) else { throw NodeConnectionStoreError.missingDefaultDestination }
      let request = try CreateNodeTaskRequest(
        sourceURL: url,
        destinationID: destinationID,
        outputMode: options.outputMode,
        selectedFormatID: options.selectedFormatID,
        selectedAudioTrackID: options.selectedAudioTrackID,
        selectedSubtitleIDs: options.selectedSubtitleIDs,
        subtitleOutput: options.subtitleOutput
      )
      let snapshot = try await client.createTask(request: request)
      replace(snapshot, preservingPendingConfigurationFor: nil)
      lastError = nil
    } catch {
      record(error: error)
      throw error
    }
  }

  private static func browserSessionDomains(for url: URL) -> Set<String>? {
    guard let host = url.host?.lowercased() else { return nil }
    if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be" {
      // YouTube's signed-in player checks the Google account cookies as well
      // as first-party YouTube cookies. Keep the scope to Google auth domains
      // (and never include unrelated Google properties) so the Node receives
      // the minimum session needed to resolve an authorized YouTube URL.
      return ["youtube.com", "youtu.be", "google.com"]
    }
    if host == "x.com" || host.hasSuffix(".x.com") || host == "twitter.com" || host.hasSuffix(".twitter.com") {
      return ["x.com", "twitter.com"]
    }
    if host == "instagram.com" || host.hasSuffix(".instagram.com") { return ["instagram.com"] }
    if host == "pornhub.com" || host.hasSuffix(".pornhub.com") { return ["pornhub.com"] }
    return nil
  }

  static func isYouTubeURL(_ url: URL) -> Bool {
    guard let host = url.host?.lowercased() else { return false }
    return host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be"
  }

  func syncBrowserSessions(_ payload: NodeBrowserSessionPayload) async throws {
    do {
      let client = try activeClient()
      try await client.syncBrowserSessions(payload)
      lastError = nil
    } catch {
      record(error: error)
      throw error
    }
  }

  func createDestination(named name: String) async throws -> NodeDestination {
    do {
      let client = try activeClient()
      let destination = try await client.createDestination(name: name)
      cachedPeerStatus = nil
      if !destinations.contains(where: { $0.id == destination.id }) {
        destinations.append(destination)
      }
      selectedDestinationID = destination.id
      lastError = nil
      return destination
    } catch {
      record(error: error)
      throw error
    }
  }

  func directoryRoots() async throws -> NodeDirectoryListing {
    let client = try activeClient()
    return try await client.directoryRoots()
  }

  func directoryContents(id: UUID) async throws -> NodeDirectoryListing {
    let client = try activeClient()
    return try await client.directoryContents(id: id)
  }

  func createDirectory(parentID: UUID, name: String) async throws -> NodeDirectoryEntry {
    let client = try activeClient()
    return try await client.createDirectory(parentID: parentID, name: name)
  }

  func registerDestination(directoryID: UUID) async throws -> NodeDestination {
    let client = try activeClient()
    let destination = try await client.registerDestination(directoryID: directoryID)
    cachedPeerStatus = nil
    if !destinations.contains(where: { $0.id == destination.id }) { destinations.append(destination) }
    selectedDestinationID = destination.id
    return destination
  }

  func selectDestination(id: UUID) {
    guard visibleDestinations.contains(where: { $0.id == id }) else { return }
    selectedDestinationID = id
  }

  func isSelectedDestination(_ id: UUID) -> Bool {
    selectedDestinationID == id
  }

  func perform(_ action: NodeTaskAction, taskID: UUID) async throws {
    let generation = connectionGeneration
    do {
      let client = try activeClient()
      if action == .retry,
         let sourceURL = tasks.first(where: { $0.id == taskID })?.sourceURL {
        try await prepareAuthorization(for: sourceURL, client: client)
      }
      if action == .start || action == .retry {
        while let update = configurationTasks[taskID] {
          await update.value
          try requireCurrentConnection(generation)
        }
        // Retry of a terminal task re-inspects the source; its previous settings are no longer editable.
        let state = tasks.first(where: { $0.id == taskID })?.state
        let reinspecting = action == .retry && (state == .failed || state == .cancelled)
        if !reinspecting && unconfirmedTaskIDs.contains(taskID) {
          throw NodeConnectionStoreError.configurationNotConfirmed
        }
      }
      try requireCurrentConnection(generation)
      guard self.client === client else { throw NodeConnectionStoreError.connectionLost }
      try await client.perform(action, taskID: taskID)
      try requireCurrentConnection(generation)
      if action == .retry { unconfirmedTaskIDs.remove(taskID) }
      if action == .deleteRecord {
        unconfirmedTaskIDs.remove(taskID)
        tasks.removeAll { $0.id == taskID }
      }
      lastError = nil
    } catch {
      guard generation == connectionGeneration else { throw CancellationError() }
      record(error: error)
      throw error
    }
  }

  private func prepareAuthorization(for url: URL, client: NodeClient) async throws {
    guard Self.isYouTubeURL(url) else {
      guard !usesWebsiteCenter else { return }
      // Preserve the pre-policy behavior for public/non-YouTube sites: a
      // best-effort browser refresh may be attempted, but it never becomes a
      // YouTube authorization gate or blocks task creation.
      do { try await syncBrowserSessionIfNeeded(for: url, client: client) } catch { }
      return
    }
    guard let domains = Self.browserSessionDomains(for: url) else { return }
    let authorization = youtubeAuthorizationStatus
    switch authorization.policy {
    case .nodeBrowser:
      // Unknown may be a visitor, a restarted Node or a pending challenge.
      // The Node refreshes its own browser before enqueue and retry.
      guard usesWebsiteCenter || authorization.state == .ready || authorization.state == .unknown else {
        throw NodeConnectionStoreError.nodeBrowserLoginRequired
      }
    case .connectedClientSession:
      guard browserSessionSyncEnabled, browserSessionProvider != nil else {
        throw NodeConnectionStoreError.connectedClientSessionUnavailable
      }
      try await syncBrowserSession(for: url, domains: domains, client: client)
    }
  }

  private func syncBrowserSession(for url: URL, domains: Set<String>, client: NodeClient) async throws {
    guard let browserSessionProvider else {
      throw NodeConnectionStoreError.connectedClientSessionUnavailable
    }
    let envelope = try await browserSessionBroker.authorize(
      provider: browserSessionProvider,
      domains: domains,
      ttl: BrowserSessionBroker.maximumTTL
    )
    try await client.syncBrowserSession(envelope)
  }

  private func syncBrowserSessionIfNeeded(for url: URL, client: NodeClient) async throws {
    guard browserSessionSyncEnabled,
          let domains = Self.browserSessionDomains(for: url) else { return }
    try await syncBrowserSession(for: url, domains: domains, client: client)
  }

  func configure(taskID: UUID, configuration: NodeTaskConfiguration) async throws {
    do {
      let client = try activeClient()
      let snapshot = try await client.configure(
        taskID: taskID,
        configuration: configuration
      )
      recordConfirmedConfiguration(snapshot, for: taskID)
      replace(snapshot, preservingPendingConfigurationFor: taskID)
      lastError = nil
    } catch {
      record(error: error)
      throw error
    }
  }

  func record(error: Error) {
    lastError = error
  }

  /// Applies a user interaction to the latest desired Node configuration and
  /// sends complete configurations one-at-a-time for each task. Keeping this
  /// state beside polling prevents a stale task snapshot from dropping a
  /// selection made while an earlier request is in flight.
  func mutateConfiguration(
    taskID: UUID,
    update: (inout NodeTaskConfiguration) -> Void
  ) {
    guard let snapshot = tasks.first(where: { $0.id == taskID }) else { return }
    var configuration = pendingConfigurations[taskID] ?? snapshot.configuration
    update(&configuration)
    pendingConfigurations[taskID] = configuration
    configurationRevisions[taskID, default: 0] &+= 1
    replace(snapshot.applying(configuration), preservingPendingConfigurationFor: nil)

    guard configurationTasks[taskID] == nil else { return }
    configurationTasks[taskID] = Task { @MainActor [weak self] in
      await self?.drainConfigurationMutations(taskID: taskID, initial: snapshot.configuration)
    }
  }

  func waitForConfigurationUpdates() async {
    while !configurationTasks.isEmpty {
      let activeTasks = Array(configurationTasks.values)
      for task in activeTasks {
        await task.value
      }
    }
  }

  /// Returns a Finder-safe SMB URL only for a completed task with a valid
  /// Node-published relative output and SMB root mapping.
  func revealURL(for taskID: UUID) -> URL? {
    if let url = tasks.first(where: { $0.id == taskID })?.mountedShare?.mountedURL() { return url }
    guard let snapshot = tasks.first(where: { $0.id == taskID }),
          snapshot.state == .completed,
          let shareRoot = smbShareRootURL,
          let relativePath = snapshot.outputRelativePath else {
      return nil
    }
    return try? SMBRevealURLBuilder.url(shareRoot: shareRoot, relativePath: relativePath)
  }

  private func fetchRemoteState(expectedGeneration: UInt? = nil, timeout: Duration? = nil) async throws {
    let expectedGeneration = expectedGeneration ?? connectionGeneration
    try requireCurrentConnection(expectedGeneration)
    refreshSequence &+= 1
    let currentRefresh = refreshSequence
    activeRefreshes.insert(currentRefresh)
    defer {
      activeRefreshes.remove(currentRefresh)
      if expectedGeneration == connectionGeneration {
        discardExpiredConfirmedConfigurations()
      }
    }

    let client = try activeClient()
    // Do not serialize a second WAN round trip ahead of every progress tick.
    let status: NodeStatusResponse
    if client.transportKind.isRemote, let cachedPeerStatus,
       cachedPeerStatus.expires > .now, selectedNode != nil {
      status = cachedPeerStatus.value
    } else {
      status = try await client.status(timeout: timeout)
      try requireCurrentConnection(expectedGeneration)
      if client.transportKind.isRemote {
        cachedPeerStatus = (status, .now + .seconds(10))
      }
    }
    try requireCurrentConnection(expectedGeneration)
    let snapshots = try await client.tasks(timeout: timeout)
    try requireCurrentConnection(expectedGeneration)
    guard self.client === client else { return }
    applyRemoteState(status, snapshots, currentRefresh)
  }

  private func applyRemoteState(_ status: NodeStatusResponse, _ snapshots: [NodeTaskSnapshot], _ currentRefresh: UInt) {
    selectedNode = status.descriptor
    siteAuthorizations = Self.normalizedSiteAuthorizations(status.siteAuthorizations)
    usesWebsiteCenter = status.websiteAuthorizationSummaries != nil
    var seen = Set<WebsiteSite>()
    websiteSummaries = status.websiteAuthorizationSummaries?.filter { seen.insert($0.site).inserted }
      ?? [.youtube(youtubeAuthorizationStatus)]
    // A legacy v1 Node can omit this recently-added field. Preserve a value
    // previously obtained from the same Node rather than clearing the cache
    // during a transient/legacy status refresh.
    if let publishedDestinationID = status.defaultDestinationID {
      defaultDestinationID = publishedDestinationID
    }
    destinations = status.destinations
    if selectedDestinationID == nil || !visibleDestinations.contains(where: { $0.id == selectedDestinationID }) {
      if let defaultDestinationID, hiddenDestinationIDs.contains(defaultDestinationID) {
        selectedDestinationID = visibleDestinations.first?.id
      } else {
        selectedDestinationID = defaultDestinationID
      }
    }
    // Unlike the destination identifier, an omitted SMB mapping is not safe
    // to retain: only the latest Node-published mapping may reveal a file.
    smbShareRootURL = status.smbShareRootURL
    tasks = snapshots.map { snapshot in
      if let configuration = pendingConfigurations[snapshot.id] {
        return snapshot.applying(configuration)
      }
      if let confirmedConfiguration = confirmedConfigurations[snapshot.id],
         currentRefresh <= confirmedConfiguration.protectedThroughRefresh {
        return snapshot.applying(confirmedConfiguration.configuration)
      }
      return snapshot
    }
    connectionState = .connected
  }

  private static func normalizedSiteAuthorizations(
    _ statuses: [NodeSiteAuthorizationStatus]
  ) -> [NodeSiteAuthorizationStatus] {
    guard statuses.contains(where: { $0.site == .youTube }) else {
      return statuses + [NodeSiteAuthorizationStatus(
        site: .youTube,
        policy: .nodeBrowser,
        state: .unknown,
        checkedAt: nil
      )]
    }
    return statuses
  }

  private func requireCurrentConnection(_ generation: UInt) throws {
    guard generation == connectionGeneration else { throw CancellationError() }
    try Task.checkCancellation()
  }

  private func handleUnexpectedTransportClose(
    _ reason: PeerTransportCloseReason,
    expectedGeneration: UInt
  ) {
    guard expectedGeneration == connectionGeneration, client != nil else { return }
    let presentedError: Error = reason == .signedOut
      ? PeerTransportError.unauthorized
      : NodeConnectionStoreError.connectionLost
    _ = invalidateConnection()
    connectionState = .disconnected(presentedError.localizedDescription)
    record(error: presentedError)
  }

  private func drainConfigurationMutations(taskID: UUID, initial: NodeTaskConfiguration) async {
    var confirmed = initial
    while let configuration = pendingConfigurations[taskID] {
      let revision = configurationRevisions[taskID, default: 0]
      do {
        let client = try activeClient()
        let snapshot = try await client.configure(
          taskID: taskID,
          configuration: configuration
        )
        guard !Task.isCancelled else { return }
        guard snapshot.id == taskID else { throw NodeClientError.invalidResponse }
        confirmed = snapshot.configuration
        if configurationRevisions[taskID] == revision {
          guard confirmed == configuration else { throw NodeConnectionStoreError.configurationNotConfirmed }
          unconfirmedTaskIDs.remove(taskID)
          pendingConfigurations[taskID] = nil
          recordConfirmedConfiguration(snapshot, for: taskID)
          replace(snapshot, preservingPendingConfigurationFor: nil)
        } else {
          replace(snapshot, preservingPendingConfigurationFor: taskID)
        }
        lastError = nil
      } catch {
        guard !Task.isCancelled else { return }
        if configurationRevisions[taskID] == revision {
          unconfirmedTaskIDs.insert(taskID)
          record(error: error)
          pendingConfigurations[taskID] = nil
          if let current = tasks.first(where: { $0.id == taskID }) {
            let restored = current.applying(confirmed)
            recordConfirmedConfiguration(restored, for: taskID)
            replace(restored, preservingPendingConfigurationFor: nil)
          }
        }
      }
    }
    configurationTasks[taskID] = nil
    configurationRevisions[taskID] = nil
  }

  private func replace(
    _ snapshot: NodeTaskSnapshot,
    preservingPendingConfigurationFor taskID: UUID?
  ) {
    let displayedSnapshot: NodeTaskSnapshot
    if let taskID,
       let pendingConfiguration = pendingConfigurations[taskID] {
      displayedSnapshot = snapshot.applying(pendingConfiguration)
    } else {
      displayedSnapshot = snapshot
    }
    if let index = tasks.firstIndex(where: { $0.id == displayedSnapshot.id }) {
      tasks[index] = displayedSnapshot
    } else {
      tasks.append(displayedSnapshot)
    }
  }

  private func recordConfirmedConfiguration(_ snapshot: NodeTaskSnapshot, for taskID: UUID) {
    confirmedConfigurations[taskID] = ConfirmedConfiguration(
      configuration: snapshot.configuration,
      protectedThroughRefresh: refreshSequence
    )
  }

  private func discardExpiredConfirmedConfigurations() {
    confirmedConfigurations = confirmedConfigurations.filter { _, confirmedConfiguration in
      activeRefreshes.contains { $0 <= confirmedConfiguration.protectedThroughRefresh }
    }
  }

  private func activeClient() throws -> NodeClient {
    guard let client, connectedNodeInstallationID != nil else {
      throw NodeConnectionStoreError.notConnected
    }
    return client
  }
}

extension NodeTaskSnapshot {
  var configuration: NodeTaskConfiguration {
    NodeTaskConfiguration(
      outputMode: outputMode,
      audioOutputFormat: audioOutputFormat,
      selectedFormatID: selectedFormatID,
      selectedAudioTrackID: selectedAudioTrackID,
      selectedSubtitleIDs: selectedSubtitleIDs,
      subtitleOutput: subtitleOutput
    )
  }

  func applying(_ configuration: NodeTaskConfiguration) -> Self {
    var row = Self(
      id: id,
      sourceURL: sourceURL,
      state: state,
      title: title,
      thumbnailURL: thumbnailURL,
      selectedFormatID: configuration.selectedFormatID,
      progress: progress,
      downloadSpeed: downloadSpeed,
      failureMessage: failureMessage,
      outputRelativePath: outputRelativePath,
      destinationID: destinationID,
      outputMode: configuration.outputMode,
      audioOutputFormat: configuration.audioOutputFormat,
      availableFormats: availableFormats,
      selectedAudioTrackID: configuration.selectedAudioTrackID,
      audioNotice: audioNotice,
      availableAudioTracks: availableAudioTracks,
      selectedSubtitleIDs: configuration.selectedSubtitleIDs,
      availableSubtitles: availableSubtitles,
      subtitleOutput: configuration.subtitleOutput
    )
    row.mountedShare = mountedShare
    return row
  }

  var displayTask: DownloadTask {
    let sourceURL = sourceURL ?? URL(string: "https://clipray.invalid/remote-task/\(id.uuidString)")!
    var display = DownloadTask(
      id: id,
      sourceURL: sourceURL,
      state: state,
      title: title,
      thumbnailURL: thumbnailURL ?? YouTubeArtwork.url(for: sourceURL),
      availableFormats: availableFormats,
      selectedFormatID: selectedFormatID,
      availableAudioTracks: availableAudioTracks,
      selectedAudioTrackID: selectedAudioTrackID,
      availableSubtitles: availableSubtitles,
      selectedSubtitleIDs: selectedSubtitleIDs,
      subtitleOutput: subtitleOutput,
      outputMode: outputMode,
      audioOutputFormat: audioOutputFormat,
      destinationURL: nil,
      targetPath: nil,
      failureMessage: failureMessage,
      downloadSpeed: downloadSpeed
    )
    display.audioNotice = audioNotice
    display.previewShare = mountedShare
    return display
  }
}
