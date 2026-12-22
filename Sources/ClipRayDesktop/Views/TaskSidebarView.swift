// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import ClipRayCore

enum TaskCategory: String, CaseIterable, Identifiable {
  case all
  case downloading
  case queued
  case inspecting
  case ready
  case completed
  case failed
  case cancelled

  var id: Self { self }

  func title(using strings: AppStrings) -> String {
    switch self {
    case .all: strings.allTasks
    case .downloading: strings.downloading
    case .queued: strings.queued
    case .inspecting: strings.inspectingLink
    case .ready: strings.ready
    case .completed: strings.completed
    case .failed: strings.failed
    case .cancelled: strings.cancelled
    }
  }

  var systemImage: String {
    switch self {
    case .all: "tray.full"
    case .downloading: "arrow.down.circle"
    case .queued: "clock"
    case .inspecting: "magnifyingglass"
    case .ready: "play.circle"
    case .completed: "checkmark.circle"
    case .failed: "exclamationmark.triangle"
    case .cancelled: "xmark.circle"
    }
  }

  @MainActor
  func tasks(from store: DownloadStore) -> [DownloadTask] {
    tasks(from: store.tasks)
  }

  func tasks(from tasks: [DownloadTask]) -> [DownloadTask] {
    switch self {
    case .all:
      tasks
    case .downloading:
      tasks.filter { $0.state == .downloading || $0.state == .merging }
    case .inspecting:
      tasks.filter { $0.state == .inspecting }
    case .ready:
      tasks.filter { $0.state == .ready }
    case .queued:
      tasks.filter { $0.state == .queued }
    case .completed:
      tasks.filter { $0.state == .completed }
    case .failed:
      tasks.filter { $0.state == .failed }
    case .cancelled:
      tasks.filter { $0.state == .cancelled }
    }
  }
}

@MainActor
struct TaskSidebarView: View {
  let language: AppLanguage
  let localDestinations: [DownloadDestination]
  let nodeName: String?
  let nodeDestinations: [NodeDestination]
  let publishedLocations: [NodeDestination]
  let setLocationHidden: (Bool, UUID) -> Void
  let allTasks: [DownloadTask]
  let selectedDestinationFilterID: UUID?
  let onSelectCategory: (TaskCategory) -> Void
  let onSelectDestination: (UUID) -> Void
  let onSelectNodeDestination: (UUID) -> Void
  let onCreateDestination: () -> Void
  let onRemoveLocation: (UUID) -> Void
  @State private var pendingRemoval: DownloadDestination?
  let selectedCategory: TaskCategory
  let selectedTaskID: DownloadTask.ID?

  private var strings: AppStrings { AppStrings(language: language) }

  var body: some View {
    VStack(spacing: 0) {
      List {
        Section(strings.tasks) {
          ForEach(TaskCategory.allCases) { category in
            let isSelected = selectedDestinationFilterID == nil && selectedCategory == category
            let categoryTaskCount = category.tasks(from: allTasks).count

            Label {
              HStack {
                Text(category.title(using: strings))
                Spacer()
                Text("\(categoryTaskCount)")
                  .foregroundStyle(isSelected ? .white : .secondary)
              }
            } icon: {
              Image(systemName: category.systemImage)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { onSelectCategory(category) }
            .fontWeight(isSelected ? .semibold : .regular)
            .foregroundStyle(isSelected ? Color.white : .primary)
            .listRowBackground(isSelected ? Color.accentColor : Color.clear)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(category.title(using: strings)), \(strings.taskCount(categoryTaskCount))")
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction { onSelectCategory(category) }
          }
        }

        Section(strings.downloadDestinations) {
          Button(action: onCreateDestination) {
            Label(strings.newDownloadDestination, systemImage: "plus")
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
          }
          .buttonStyle(.borderless)
          .accessibilityLabel(strings.newDownloadDestination)

          Text(strings.text("common.thisMac"))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          ForEach(localDestinations.isEmpty ? [AppSettings.builtInDownloadsDestination] : localDestinations) { destination in
            let isSelected = TaskListScope(
              category: selectedCategory,
              destinationID: selectedDestinationFilterID
            ).showsDestinationHighlight(for: destination.id, selectedTaskID: selectedTaskID)
            let destinationTaskCount = allTasks.filter { $0.destinationURL == destination.directoryURL }.count

            HStack {
              Label(destination.name, systemImage: destination.isBuiltIn ? "folder.fill" : "folder")
              Spacer()
              Text("\(destinationTaskCount)")
                .foregroundStyle(isSelected ? .white : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { onSelectDestination(destination.id) }
            .fontWeight(isSelected ? .semibold : .regular)
            .foregroundStyle(isSelected ? Color.white : .primary)
            .listRowBackground(isSelected ? Color.accentColor : Color.clear)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(destination.name), \(strings.taskCount(destinationTaskCount))")
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction { onSelectDestination(destination.id) }
            .contextMenu {
              if !destination.isBuiltIn {
                Button(strings.removeLocation + "…", systemImage: "minus.circle") {
                  pendingRemoval = destination
                }
              }
            }
          }
        }

        if let nodeName {
          Section {
            if nodeDestinations.isEmpty && !publishedLocations.isEmpty {
              Text(strings.allNodeLocationsHidden).foregroundStyle(.secondary)
            }
            ForEach(nodeDestinations) { destination in
              let isSelected = selectedDestinationFilterID == destination.id && selectedTaskID == nil
              HStack {
                Label(destination.name, systemImage: "externaldrive")
                Spacer()
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
              .onTapGesture { onSelectNodeDestination(destination.id) }
              .fontWeight(isSelected ? .semibold : .regular)
              .foregroundStyle(isSelected ? Color.white : .primary)
              .listRowBackground(isSelected ? Color.accentColor : Color.clear)
              .accessibilityAddTraits(.isButton)
              .accessibilityAddTraits(isSelected ? .isSelected : [])
              .accessibilityAction { onSelectNodeDestination(destination.id) }
              .contextMenu {
                Button(strings.hideNodeLocation, systemImage: "eye.slash") {
                  setLocationHidden(true, destination.id)
                }
              }
            }
          } header: {
            HStack {
              Text(strings.text("common.nodeNodeName", ["nodeName": String(describing: nodeName)]))
              Spacer()
              Menu {
                ForEach(publishedLocations) { location in
                  Toggle(location.name, isOn: Binding(
                    get: { nodeDestinations.contains { $0.id == location.id } },
                    set: { setLocationHidden(!$0, location.id) }
                  ))
                }
              } label: {
                Label(strings.manageNodeLocations, systemImage: "slider.horizontal.3")
                  .labelStyle(.iconOnly)
              }
              .menuStyle(.borderlessButton)
              .fixedSize()
              .help(strings.manageNodeLocations)
              .accessibilityLabel(strings.manageNodeLocations)
            }
          }
        }
      }
      .listStyle(.sidebar)
      .alert(strings.removeLocationTitle(pendingRemoval?.name ?? ""),
             isPresented: Binding(get: { pendingRemoval != nil },
                                  set: { if !$0 { pendingRemoval = nil } }),
             presenting: pendingRemoval) { location in
        Button(strings.cancel, role: .cancel) {}
        Button(strings.removeLocation, role: .destructive) { onRemoveLocation(location.id) }
      } message: { location in
        Text(location.directoryURL.path + "\n\n" + strings.removeLocationMessage)
      }
    }
    .navigationTitle("Reelada")
  }
}

extension DownloadTaskState {
  var systemImage: String {
    switch self {
    case .queued: "clock"
    case .inspecting: "magnifyingglass"
    case .ready: "checkmark.circle"
    case .downloading: "arrow.down.circle"
    case .merging: "arrow.triangle.merge"
    case .completed: "checkmark.circle.fill"
    case .failed: "exclamationmark.triangle.fill"
    case .cancelled: "xmark.circle"
    }
  }

  var tint: Color {
    switch self {
    case .completed: .green
    case .failed: .red
    case .cancelled: .secondary
    case .queued, .inspecting, .ready, .downloading, .merging: .accentColor
    }
  }

  func title(language: AppLanguage, progress: Double? = nil) -> String {
    let strings = AppStrings(language: language)
    return switch self {
    case .queued: strings.queued
    case .inspecting: strings.inspectingLink
    case .ready: strings.ready
    case .downloading:
      if let progress {
        strings.downloadingProgress(progress.formatted(.percent.precision(.fractionLength(0))))
      } else {
        strings.downloading
      }
    case .merging: strings.mergingMedia
    case .completed: strings.completed
    case .failed: strings.failed
    case .cancelled: strings.cancelled
    }
  }
}
