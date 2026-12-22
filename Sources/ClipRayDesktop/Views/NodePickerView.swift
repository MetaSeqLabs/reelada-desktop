// SPDX-License-Identifier: GPL-3.0-only
import ClipRayCore
import SwiftUI

@MainActor
struct NodePickerView: View {
  let connectionStore: NodeConnectionStore
  let language: AppLanguage

  @Environment(\.dismiss) private var dismiss
  @State private var accountNodes: [AccountNodeInstallation] = []
  @State private var selectedNodeID: String?
  @State private var isLoading = false
  @State private var errorMessage: Error?

  private var strings: AppStrings { AppStrings(language: language) }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text(strings.text("common.reeladaNodes"))
            .font(.title2)
          Text(strings.text("common.chooseAnActiveNodeRegisteredToYourAccountReelada"))
          .foregroundStyle(.secondary)
        }
        Spacer()
        Button(strings.text("common.done")) { dismiss() }
      }

      if let selectedNode = connectionStore.selectedNode {
        GroupBox(strings.text("common.connectedNode")) {
          HStack {
            VStack(alignment: .leading) {
              Text(selectedNode.name)
              DisclosureGroup(strings.text("common.websiteAuthorization")) {
                ForEach(connectionStore.websiteSummaries, id: \.site) { row in
                  Text(strings.websiteLabel(row))
                    .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                }
              }
              Text(connectionDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button(strings.text("common.disconnect"), role: .destructive) {
              connectionStore.disconnect()
            }
          }
        }
      }

      GroupBox(strings.text("common.yourNodes")) {
        if isLoading && accountNodes.isEmpty {
          ProgressView()
            .frame(maxWidth: .infinity, minHeight: 120)
        } else if accountNodes.isEmpty {
          ContentUnavailableView(
            strings.text("common.noActiveNodes"),
            systemImage: "network",
            description: Text(strings.text("common.signInToReeladaNodeWithThisAccountThen"))
          )
          .frame(maxWidth: .infinity)
        } else {
          List(accountNodes) { node in
            Button {
              selectedNodeID = node.id
              errorMessage = nil
            } label: {
              HStack {
                VStack(alignment: .leading) {
                  Text(node.displayName)
                  Text(strings.text("common.versionAppVersion", ["appVersion": String(describing: node.appVersion)]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if selectedNodeID == node.id {
                  Image(systemName: "checkmark")
                    .foregroundStyle(.tint)
                }
              }
            }
            .buttonStyle(.plain)
          }
          .frame(height: 180)
        }
      }

      HStack {
        Button(strings.text("common.refresh")) {
          Task { await loadNodes() }
        }
        .disabled(isLoading || isConnecting)

        Spacer()

        Button(strings.text("common.connect"), action: connect)
          .keyboardShortcut(.defaultAction)
          .disabled(selectedNodeID == nil || isLoading || isConnecting)
      }

      if isConnecting {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text(strings.peerConnectionProgress)
            .foregroundStyle(.secondary)
        }
      }

      if let errorMessage {
        Text(localizedNodeErrorMessage(errorMessage, using: strings))
          .foregroundStyle(.red)
          .font(.callout)
      } else if let requestError = connectionStore.lastError {
        Text(localizedNodeErrorMessage(requestError, using: strings))
          .foregroundStyle(.red)
          .font(.callout)
      } else if case .disconnected = connectionStore.connectionState {
        Text(strings.nodeOperationFailed)
          .foregroundStyle(.secondary)
          .font(.callout)
      }
    }
    .padding(24)
    .frame(width: 560)
    .task { await loadNodes() }
  }

  private var isConnecting: Bool {
    connectionStore.connectionState == .connecting
  }

  private var connectionDescription: String {
    switch connectionStore.connectionKind {
    case .lan:
      return strings.text("common.localNetwork")
    case .tcp:
      return strings.text("common.directTCPTLS")
    case .webRTC:
      return strings.text("common.directRemoteConnection")
    case nil:
      return ""
    }
  }

  private func loadNodes() async {
    guard !isLoading else { return }
    isLoading = true
    defer { isLoading = false }
    do {
      accountNodes = try await connectionStore.availableNodes()
      if !accountNodes.contains(where: { $0.id == selectedNodeID }) {
        selectedNodeID = accountNodes.first?.id
      }
      errorMessage = nil
    } catch {
      accountNodes = []
      selectedNodeID = nil
      errorMessage = error
    }
  }

  private func connect() {
    guard let node = accountNodes.first(where: { $0.id == selectedNodeID }) else { return }
    errorMessage = nil
    Task {
      do {
        try await connectionStore.connect(to: node)
        connectionStore.startPolling()
        dismiss()
      } catch is CancellationError {
        // A newer selection or explicit disconnect owns the visible state.
      } catch {
        errorMessage = error
      }
    }
  }
}
