// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore
import SwiftUI

/// Browses directories explicitly authorised by the selected account Node. The browser
/// only receives opaque IDs and display labels; no Node filesystem path is
/// rendered or retained on this Mac.
@MainActor
struct RemoteDestinationPickerView: View {
  let connectionStore: NodeConnectionStore
  let language: AppLanguage

  @Environment(\.dismiss) private var dismiss
  @State private var entries: [NodeDirectoryEntry] = []
  @State private var currentDirectory: NodeDirectoryEntry?
  @State private var history: [NodeDirectoryEntry] = []
  @State private var newFolderName = ""
  @State private var errorMessage: Error?
  @State private var isLoading = false

  private var strings: AppStrings { AppStrings(language: language) }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(strings.text("common.chooseNodeFolder"))
        .font(.title2.weight(.semibold))
      Text(strings.text("common.onlyFoldersAuthorisedOnTheNodeAreShownHere"))
        .foregroundStyle(.secondary)

      HStack {
        Button(strings.text("common.back")) { goBack() }
          .disabled(history.isEmpty || isLoading)
        Text(currentDirectory?.name ?? strings.text("common.nodeStorage"))
          .font(.headline)
        Spacer()
        if isLoading { ProgressView().controlSize(.small) }
      }

      List(entries) { entry in
        Button {
          open(entry)
        } label: {
          Label(entry.name, systemImage: "folder")
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .contextMenu {
          Button(strings.text("common.useThisFolder")) { select(entry) }
        }
      }
      .frame(minHeight: 230)

      if let currentDirectory {
        HStack {
          TextField(strings.text("common.newFolderName"), text: $newFolderName)
            .textFieldStyle(.roundedBorder)
            .onSubmit { createFolder(in: currentDirectory) }
          Button(strings.text("common.create")) { createFolder(in: currentDirectory) }
            .disabled(newFolderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading)
          Button(strings.text("common.useThisFolder")) { select(currentDirectory) }
            .disabled(isLoading)
        }
      } else {
        Text(strings.text("common.openADiskOrAuthorisedRootThenChooseOr"))
          .font(.callout)
          .foregroundStyle(.secondary)
      }

      if let errorMessage { Text(localizedNodeErrorMessage(errorMessage, using: strings)).foregroundStyle(.red).font(.callout) }
      HStack { Spacer(); Button(strings.text("common.cancel")) { dismiss() } }
    }
    .padding(24)
    .frame(width: 580, height: 510)
    .task { await loadRoots() }
  }

  private func loadRoots() async {
    isLoading = true; errorMessage = nil
    defer { isLoading = false }
    do { entries = try await connectionStore.directoryRoots().entries }
    catch { errorMessage = error }
  }

  private func open(_ entry: NodeDirectoryEntry) {
    Task {
      isLoading = true; errorMessage = nil
      defer { isLoading = false }
      do {
        if let currentDirectory { history.append(currentDirectory) }
        currentDirectory = entry
        entries = try await connectionStore.directoryContents(id: entry.id).entries
      } catch { errorMessage = error }
    }
  }

  private func goBack() {
    if let previous = history.popLast() {
      Task {
        isLoading = true; errorMessage = nil
        defer { isLoading = false }
        do {
          currentDirectory = previous
          entries = try await connectionStore.directoryContents(id: previous.id).entries
        } catch { errorMessage = error }
      }
    } else {
      currentDirectory = nil
      Task { await loadRoots() }
    }
  }

  private func createFolder(in parent: NodeDirectoryEntry) {
    let name = newFolderName
    Task {
      isLoading = true; errorMessage = nil
      defer { isLoading = false }
      do {
        let entry = try await connectionStore.createDirectory(parentID: parent.id, name: name)
        newFolderName = ""
        entries.append(entry)
        entries.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      } catch { errorMessage = error }
    }
  }

  private func select(_ entry: NodeDirectoryEntry) {
    Task {
      isLoading = true; errorMessage = nil
      defer { isLoading = false }
      do { _ = try await connectionStore.registerDestination(directoryID: entry.id); dismiss() }
      catch { errorMessage = error }
    }
  }
}
