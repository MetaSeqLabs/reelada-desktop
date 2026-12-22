// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI
import ClipRayCore

@MainActor
struct ContentView: View {
  @ObservedObject var store: DownloadStore
  @ObservedObject var settings: SettingsStore
  let nodeConnection: NodeConnectionStore

  @State private var selectedCategory: TaskCategory = .all
  @State private var selectedDestinationFilterID: UUID?
  @State private var selectedTaskID: DownloadTask.ID?
  @State private var isPresentingAddLink = false
  @State private var isPresentingNodePicker = false
  @State private var isPresentingRemoteDestinationPicker = false
  @State private var isChoosingDestinationSource = false
  @State private var selectedNodeDestinationID: UUID?
  @State private var volumeRevision = 0

  /// Remote mode is a selection, not merely a connection state. An account Node
  /// can coexist with local folders in one sidebar without hijacking them.
  private var isRemoteMode: Bool { selectedNodeDestinationID != nil }
  private var nodeIsAvailable: Bool { nodeConnection.isRemoteMode }

  /// The macOS host name is often localized (for example “Mac 的 Mac mini”).
  /// Keep the sidebar stable and make clear that this is the download node.
  private var nodeDisplayName: String {
    let rawName = nodeConnection.selectedNode?.name ?? "Mac mini"
    return rawName.localizedCaseInsensitiveContains("mac mini") ? "Mac mini" : rawName
  }

  private var allTasks: [DownloadTask] {
    isRemoteMode ? nodeConnection.displayTasks : store.tasks
  }

  private var progressByTaskID: [DownloadTask.ID: Double] {
    isRemoteMode ? nodeConnection.progressByTaskID : store.progressByTaskID
  }

  private var visibleTasks: [DownloadTask] {
    if isRemoteMode {
      guard let selectedNodeDestinationID else {
        return selectedCategory.tasks(from: allTasks)
      }
      // Node snapshots intentionally do not disclose absolute paths. The
      // current selected Node directory is the execution context, so lists
      // remain stable without mirroring a path back to the controller.
      let destinationTasks = nodeConnection.tasks
        .filter { $0.destinationID == selectedNodeDestinationID }
        .map(\.displayTask)
      return selectedCategory.tasks(from: destinationTasks)
    }
    if let selectedDestination {
      return allTasks.filter { $0.destinationURL == selectedDestination.directoryURL }
    }
    return selectedCategory.tasks(from: allTasks)
  }

  private var selectedDestination: DownloadDestination? {
    guard !isRemoteMode, let selectedDestinationFilterID else { return nil }
    return settings.settings.destinations.first { $0.id == selectedDestinationFilterID }
  }

  private var visibleTaskListTitle: String {
    if isRemoteMode {
      if let selectedNodeDestinationID,
         let destination = nodeConnection.destinations.first(where: { $0.id == selectedNodeDestinationID }) {
        return destination.name
      }
      return nodeDisplayName
    }
    return selectedDestination?.name ?? selectedCategory.title(using: AppStrings(language: settings.settings.language))
  }

  private var visibleEmptySystemImage: String {
    selectedDestination == nil ? selectedCategory.systemImage : "folder"
  }

  private var selectedTask: DownloadTask? {
    guard let selectedTaskID else { return nil }
    return allTasks.first { $0.id == selectedTaskID }
  }

  var body: some View {
    let language = settings.settings.language
    let strings = AppStrings(language: language)

    NavigationSplitView {
      TaskSidebarView(
        language: language,
        localDestinations: settings.settings.destinations,
        nodeName: nodeIsAvailable ? nodeDisplayName : nil,
        nodeDestinations: nodeIsAvailable ? nodeConnection.visibleDestinations : [],
        publishedLocations: nodeConnection.destinations,
        setLocationHidden: nodeConnection.setDestinationHidden,
        allTasks: allTasks,
        selectedDestinationFilterID: selectedDestinationFilterID,
        onSelectCategory: selectCategory,
        onSelectDestination: selectDefaultDestination,
        onSelectNodeDestination: selectNodeDestination,
        onCreateDestination: createDownloadDestination,
        onRemoveLocation: removeLocalLocation,
        selectedCategory: selectedCategory,
        selectedTaskID: selectedTaskID
      )
    } detail: {
      VStack(alignment: .leading, spacing: 0) {
        if isRemoteMode, let selectedTask, let summary = nodeConnection.summary(for: selectedTask.sourceURL) {
          Label(
            strings.websiteHint(summary),
            systemImage: "person.badge.key"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(.horizontal)
          .padding(.vertical, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
          Divider()
        }
        if let selectedTask {
          TaskDetailView(
            task: selectedTask,
            isRemote: isRemoteMode,
            canRevealInFinder: finderURL != nil,
            progress: progressByTaskID[selectedTask.id],
            transferredBytes: isRemoteMode ? nil : store.transferredBytesByTaskID[selectedTask.id],
            language: language,
            destinations: isRemoteMode ? [] : settings.settings.destinations,
            defaultDestinationID: isRemoteMode ? nil : settings.settings.selectedDestinationID,
            onBackToQueue: { selectedTaskID = nil },
            onCancel: cancelSelectedTask,
            onStartDownload: startSelectedDownload,
            onSelectFormat: selectFormat,
            onSelectOutputMode: selectOutputMode,
            onSelectAudioOutputFormat: selectAudioOutputFormat,
            onSelectDestination: selectTaskDestination,
            onSelectAudioTrack: selectAudioTrack,
            onToggleSubtitle: toggleSubtitle,
            onClearSubtitles: clearSubtitles,
            onSelectSubtitleOutput: selectSubtitleOutput,
            onRetry: retrySelectedTask,
            onDeleteRecord: deleteSelectedTaskRecord,
            onRevealInFinder: revealDownloadFolder
          )
        } else {
          CategoryQueueView(
            title: visibleTaskListTitle,
            emptySystemImage: visibleEmptySystemImage,
            tasks: visibleTasks,
            progressByTaskID: progressByTaskID,
            language: language,
            onSelectTask: { selectedTaskID = $0 }
          )
        }
      }
    }
    .navigationSplitViewStyle(.balanced)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if isRemoteMode, nodeConnection.lastError != nil {
        Text(nodeConnection.lastError.map { localizedNodeErrorMessage($0, using: strings) } ?? strings.nodeOperationFailed)
          .font(.callout)
          .foregroundStyle(.red)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal)
          .padding(.vertical, 10)
          .background(.bar)
      }
    }
    .toolbar {
      ToolbarItemGroup(placement: .primaryAction) {
        Button(strings.nodeConnections, systemImage: "network") {
          isPresentingNodePicker = true
        }
        .help(strings.nodeConnections)

        Button(strings.addLink, systemImage: "plus") {
          isPresentingAddLink = true
        }
        .keyboardShortcut("n", modifiers: .command)

        Button(strings.cancel, systemImage: "xmark.circle") {
          cancelSelectedTask()
        }
        .disabled(!canCancelSelectedTask)

        Button(strings.downloadTitle(selectedTask), systemImage: "arrow.down.circle") {
          startSelectedDownload()
        }
        .help(strings.downloadTitle(selectedTask))
        .disabled(selectedTask?.canStartMedia != true)

        Button(strings.retry, systemImage: "arrow.clockwise") {
          retrySelectedTask()
        }
        .disabled(!canRetrySelectedTask)

        Button(strings.deleteRecord, systemImage: "trash", role: .destructive) {
          deleteSelectedTaskRecord()
        }
        .disabled(!(selectedTask?.state.isTerminal ?? false))

        Button(strings.openInFinder, systemImage: "folder") {
          revealDownloadFolder()
        }
        .disabled(finderURL == nil)

        SettingsLink {
          Label(strings.settings, systemImage: "gearshape")
        }
      }
    }
    .sheet(isPresented: $isPresentingAddLink) {
      AddLinkView(
        language: language,
        isRemoteMode: isRemoteMode,
        websiteSummaries: isRemoteMode ? nodeConnection.websiteSummaries : []
      ) { url, options in
        try await addLink(url, remoteOptions: options)
      } onSuccess: {
        isPresentingAddLink = false
      }
    }
    .sheet(isPresented: $isPresentingNodePicker) {
      VStack(spacing: 18) {
        Text(strings.text("common.communityBuildNoNodeServiceConfiguredLocalDownloadsRemain"))
        Button(strings.text("common.done")) { isPresentingNodePicker = false }
      }.padding(28)
    }
    .sheet(isPresented: $isPresentingRemoteDestinationPicker) {
      RemoteDestinationPickerView(connectionStore: nodeConnection, language: language)
    }
    .confirmationDialog(strings.text("common.createDownloadLocation"), isPresented: $isChoosingDestinationSource, titleVisibility: .visible) {
      Button(strings.text("common.thisMac")) { createLocalDownloadDestination() }
      if nodeIsAvailable {
        Button(strings.text("common.nodeNodeName", ["nodeName": nodeConnection.selectedNode?.name ?? "Reelada Node"])) {
          isPresentingRemoteDestinationPicker = true
        }
      }
      Button(strings.text("common.cancel"), role: .cancel) {}
    } message: {
      Text(strings.text("common.chooseWhereTheNewDownloadFolderLives"))
    }
    .task {
      nodeConnection.startPolling()
    }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
      volumeRevision &+= 1
    }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
      volumeRevision &+= 1
    }
    .onDisappear {
      nodeConnection.stopPolling()
    }
    .onChange(of: selectedCategory) { _, _ in
      selectedTaskID = nil
    }
    // LAN can connect before the initial directory snapshot arrives.
    .onChange(of: nodeConnection.readyLocationNodeID, initial: true) { _, node in
      if node != nil, let first = nodeConnection.visibleDestinations.first {
        selectNodeDestination(first.id)
      } else if isRemoteMode {
        selectDefaultDestination(settings.settings.resolvedDestination.id)
      }
    }
    .onChange(of: nodeConnection.visibleDestinations.map(\.id)) { _, ids in
      guard let current = selectedNodeDestinationID, !ids.contains(current) else { return }
      if let next = TaskListScope.visibleSelection(current, in: ids) {
        selectNodeDestination(next)
      } else {
        selectDefaultDestination(settings.settings.resolvedDestination.id)
      }
    }
    .onChange(of: visibleTasks.map(\.id)) { _, _ in
      clearSelectionIfFilteredOut()
    }
    .onChange(of: settings.settings) { _, newSettings in
      store.update(settings: newSettings)
    }
  }

  private var canCancelSelectedTask: Bool {
    guard let state = selectedTask?.state else { return false }
    return switch state {
    case .queued, .inspecting, .ready, .downloading, .merging: true
    case .completed, .failed, .cancelled: false
    }
  }

  private var canRetrySelectedTask: Bool {
    selectedTask?.state == .failed || selectedTask?.state == .cancelled
  }

  private func addLink(_ url: URL, remoteOptions: NodeTaskOptions) async throws {
    if isRemoteMode {
      guard let selectedNodeDestinationID,
            nodeConnection.visibleDestinations.contains(where: { $0.id == selectedNodeDestinationID }) else {
        throw NodeConnectionStoreError.missingDefaultDestination
      }
      nodeConnection.selectDestination(id: selectedNodeDestinationID)
      try await nodeConnection.enqueue(url, options: remoteOptions)
    } else {
      store.enqueue(url: url)
    }
    let nextScope = TaskListScope(category: selectedCategory, destinationID: selectedDestinationFilterID).afterAddingTask()
    selectedCategory = nextScope.category
    selectedDestinationFilterID = nextScope.destinationID
    selectedTaskID = nil
  }


  private func clearSelectionIfFilteredOut() {
    guard let selectedTaskID else { return }
    if !visibleTasks.contains(where: { $0.id == selectedTaskID }) {
      self.selectedTaskID = nil
    }
  }

  private func cancelSelectedTask() {
    guard let selectedTaskID else { return }
    if isRemoteMode {
      performRemote(.cancel, taskID: selectedTaskID)
    } else {
      Task { await store.cancel(taskID: selectedTaskID) }
    }
  }

  private func retrySelectedTask() {
    guard let selectedTaskID else { return }
    if isRemoteMode {
      performRemote(.retry, taskID: selectedTaskID)
    } else {
      store.retry(taskID: selectedTaskID)
    }
  }

  private func deleteSelectedTaskRecord() {
    guard let selectedTaskID else { return }
    self.selectedTaskID = nil
    if isRemoteMode {
      performRemote(.deleteRecord, taskID: selectedTaskID)
    } else {
      store.deleteRecord(taskID: selectedTaskID)
    }
  }

  private func startSelectedDownload() {
    guard let selectedTaskID else { return }
    if isRemoteMode {
      performRemote(.start, taskID: selectedTaskID)
    } else {
      store.startDownload(taskID: selectedTaskID)
    }
  }

  private func performRemote(_ action: NodeTaskAction, taskID: UUID) {
    Task {
      do {
        try await nodeConnection.perform(action, taskID: taskID)
      } catch {
        // The store publishes the request failure to the remote-mode banner.
      }
    }
  }

  private func selectFormat(_ formatID: String) {
    guard let selectedTaskID else { return }
    if isRemoteMode {
      updateRemoteConfiguration(taskID: selectedTaskID) { $0.selectedFormatID = formatID }
      return
    }
    store.selectFormat(taskID: selectedTaskID, formatID: formatID)
  }

  private func selectOutputMode(_ mode: DownloadOutputMode) {
    guard let selectedTaskID else { return }
    if isRemoteMode {
      updateRemoteConfiguration(taskID: selectedTaskID) { $0.outputMode = mode }
      return
    }
    store.selectOutputMode(taskID: selectedTaskID, mode: mode)
  }

  private func selectAudioOutputFormat(_ format: AudioOutputFormat) {
    guard let selectedTaskID else { return }
    if isRemoteMode {
      updateRemoteConfiguration(taskID: selectedTaskID) { $0.audioOutputFormat = format }
      return
    }
    store.selectAudioOutputFormat(taskID: selectedTaskID, format: format)
  }

  private func selectTaskDestination(_ destinationID: UUID) {
    guard !isRemoteMode, let selectedTaskID else { return }
    store.selectDestination(taskID: selectedTaskID, destinationID: destinationID)
  }

  private func selectDefaultDestination(_ destinationID: UUID) {
    selectedNodeDestinationID = nil
    settings.settings.selectDestination(id: destinationID)
    selectedCategory = .all
    selectedDestinationFilterID = destinationID
    selectedTaskID = nil
  }

  private func selectCategory(_ category: TaskCategory) {
    selectedCategory = category
    selectedDestinationFilterID = nil
    selectedTaskID = nil
  }

  private func removeLocalLocation(_ id: UUID) {
    guard settings.settings.destinations.contains(where: { $0.id == id && !$0.isBuiltIn }) else { return }
    settings.settings.removeDestination(id: id)
    guard !isRemoteMode else { return }
    let scope = TaskListScope(category: selectedCategory, destinationID: selectedDestinationFilterID)
    let next = scope.afterRemovingLocation(id)
    if next != scope { selectCategory(next.category) }
  }

  private func createDownloadDestination() {
    isChoosingDestinationSource = true
  }

  private func createLocalDownloadDestination() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = settings.settings.resolvedDestination.directoryURL
    panel.prompt = AppStrings(language: settings.settings.language).newDownloadDestination

    NSApp.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK, let directoryURL = panel.url else { return }
    settings.settings.addDestination(directoryURL: directoryURL)
    selectedNodeDestinationID = nil
    selectedCategory = .all
    selectedDestinationFilterID = settings.settings.selectedDestinationID
    selectedTaskID = nil
  }

  private func selectNodeDestination(_ destinationID: UUID) {
    guard nodeConnection.visibleDestinations.contains(where: { $0.id == destinationID }) else { return }
    selectedNodeDestinationID = destinationID
    nodeConnection.selectDestination(id: destinationID)
    selectedCategory = .all
    selectedDestinationFilterID = destinationID
    selectedTaskID = nil
  }

  private func selectAudioTrack(_ audioTrackID: String) {
    guard let selectedTaskID else { return }
    if isRemoteMode {
      updateRemoteConfiguration(taskID: selectedTaskID) { $0.selectedAudioTrackID = audioTrackID }
      return
    }
    store.selectAudioTrack(taskID: selectedTaskID, audioTrackID: audioTrackID)
  }

  private func toggleSubtitle(_ subtitleID: String) {
    guard let selectedTaskID else { return }
    if isRemoteMode {
      updateRemoteConfiguration(taskID: selectedTaskID) { configuration in
        if let index = configuration.selectedSubtitleIDs.firstIndex(of: subtitleID) {
          configuration.selectedSubtitleIDs.remove(at: index)
        } else {
          configuration.selectedSubtitleIDs.append(subtitleID)
        }
      }
      return
    }
    store.toggleSubtitle(taskID: selectedTaskID, subtitleID: subtitleID)
  }

  private func clearSubtitles() {
    guard let selectedTaskID else { return }
    if isRemoteMode {
      updateRemoteConfiguration(taskID: selectedTaskID) { $0.selectedSubtitleIDs = [] }
      return
    }
    store.clearSubtitles(taskID: selectedTaskID)
  }

  private func selectSubtitleOutput(_ output: SubtitleOutput) {
    guard let selectedTaskID else { return }
    if isRemoteMode {
      updateRemoteConfiguration(taskID: selectedTaskID) { $0.subtitleOutput = output }
      return
    }
    store.selectSubtitleOutput(taskID: selectedTaskID, output: output)
  }

  private func updateRemoteConfiguration(
    taskID: UUID,
    update: (inout NodeTaskConfiguration) -> Void
  ) {
    nodeConnection.mutateConfiguration(taskID: taskID, update: update)
  }

  private var finderURL: URL? {
    // Mount changes need not change any task snapshot.
    _ = volumeRevision
    guard let task = selectedTask else { return nil }
    return isRemoteMode ? nodeConnection.revealURL(for: task.id)
      : task.finderDestination ?? settings.settings.resolvedDestination.directoryURL
  }

  private func revealDownloadFolder() {
    guard let url = finderURL else { return }
    if !url.isFileURL || url.hasDirectoryPath {
      NSWorkspace.shared.open(url)
    } else {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    }
  }
}
