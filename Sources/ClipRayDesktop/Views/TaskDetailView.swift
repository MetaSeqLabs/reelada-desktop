// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import ClipRayCore

@MainActor
struct TaskDetailView: View {
  let task: DownloadTask?
  let isRemote: Bool
  let canRevealInFinder: Bool
  let progress: Double?
  let transferredBytes: Int64?
  let language: AppLanguage
  let destinations: [DownloadDestination]
  let defaultDestinationID: UUID?
  let onBackToQueue: () -> Void
  let onCancel: () -> Void
  let onStartDownload: () -> Void
  let onSelectFormat: (String) -> Void
  let onSelectOutputMode: (DownloadOutputMode) -> Void
  let onSelectAudioOutputFormat: (AudioOutputFormat) -> Void
  let onSelectDestination: (UUID) -> Void
  let onSelectAudioTrack: (String) -> Void
  let onToggleSubtitle: (String) -> Void
  let onClearSubtitles: () -> Void
  let onSelectSubtitleOutput: (SubtitleOutput) -> Void
  let onRetry: () -> Void
  let onDeleteRecord: () -> Void
  let onRevealInFinder: () -> Void

  var body: some View {
    let strings = AppStrings(language: language)

    Group {
      if let task {
        ScrollView {
          VStack(alignment: .leading, spacing: 20) {
            thumbnail(for: task)

            LabeledContent(strings.status) {
              Label(task.state.title(language: language, progress: progress), systemImage: task.state.systemImage)
                .foregroundStyle(task.state.tint)
            }

            LabeledContent(strings.title) {
              Text(task.title ?? task.sourceURL.host(percentEncoded: false) ?? strings.download)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
            }

            Picker(strings.downloadOutputMode, selection: Binding(
              get: { task.outputMode },
              set: { onSelectOutputMode($0) }
            )) {
              ForEach(DownloadOutputMode.allCases) { mode in
                Text(strings.downloadOutputModeName(mode)).tag(mode)
                  .disabled(mode == .audioOnly && task.audioNotice != nil)
              }
            }
            .disabled(task.state != .ready)

            if task.outputMode != .audioOnly, !task.availableFormats.isEmpty {
              Picker(strings.formatQuality, selection: Binding(
                get: { task.selectedFormatID ?? task.availableFormats.first?.id ?? "" },
                set: { selectedFormatID in onSelectFormat(selectedFormatID) }
              )) {
                ForEach(task.availableFormats) { format in
                  Text(format.label).tag(format.id)
                }
              }
              .disabled(task.state != .ready)
            } else if task.outputMode != .audioOnly, let format = task.selectedFormat {
              LabeledContent(strings.formatQuality, value: format.label)
            }

            if task.outputMode != .audioOnly, let format = task.selectedFormat {
              LabeledContent(strings.estimatedFileSize) {
                Text(format.estimatedFileSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? strings.unknownFileSize)
              }
            }

            if task.outputMode == .audioOnly {
              Picker(strings.audioOutputFormat, selection: Binding(
                get: { task.audioOutputFormat },
                set: { onSelectAudioOutputFormat($0) }
              )) {
                ForEach(AudioOutputFormat.allCases) { format in
                  Text(strings.audioOutputFormatName(format)).tag(format)
                }
              }
              .disabled(task.state != .ready)
            }

            if !destinations.isEmpty {
              Picker(strings.downloadDestination, selection: Binding(
                get: {
                  destinations.first(where: { $0.directoryURL == task.destinationURL })?.id
                    ?? defaultDestinationID
                    ?? destinations.first!.id
                },
                set: { destinationID in onSelectDestination(destinationID) }
              )) {
                ForEach(destinations) { destination in
                  Text(destination.name).tag(destination.id)
                }
              }
              .disabled(isRemote || task.state != .ready)
            }

            if task.shouldShowAudioTrackControl {
              Picker(strings.audioTrack, selection: Binding(
                get: { task.selectedAudioTrackID ?? task.availableAudioTracks.first?.id ?? "" },
                set: { audioTrackID in onSelectAudioTrack(audioTrackID) }
              )) {
                ForEach(task.availableAudioTracks) { track in
                  Text(strings.audioTrackLabel(track)).tag(track.id)
                }
              }
              .disabled(task.state != .ready)
            }

            if task.outputMode == .audioOnly {
              LabeledContent(strings.subtitles, value: strings.noSubtitles)
                .foregroundStyle(.secondary)
            } else if !task.availableSubtitles.isEmpty {
              LabeledContent(strings.subtitles) {
                Menu {
                  Button(strings.noSubtitles, action: onClearSubtitles)
                  Divider()
                ForEach(task.availableSubtitles) { subtitle in
                    Button {
                      onToggleSubtitle(subtitle.id)
                    } label: {
                      if task.selectedSubtitleIDs.contains(subtitle.id) {
                        Label(strings.subtitleLabel(subtitle), systemImage: "checkmark")
                      } else {
                        Text(strings.subtitleLabel(subtitle))
                      }
                    }
                  }
                } label: {
                  HStack(spacing: 6) {
                    Text(subtitleSelectionLabel(for: task, strings: strings))
                    Image(systemName: "chevron.up.chevron.down")
                  }
                }
                .menuStyle(.borderedButton)
              }
              .disabled(task.state != .ready)
            }

            if task.outputMode == .separateStreams, !task.selectedSubtitleIDs.isEmpty {
              LabeledContent(strings.subtitleOutput, value: strings.subtitleOutputName(.externalSRT))
                .foregroundStyle(.secondary)
            } else if task.outputMode != .audioOnly, !task.selectedSubtitleIDs.isEmpty {
              Picker(strings.subtitleOutput, selection: Binding(
                get: { task.subtitleOutput },
                set: { onSelectSubtitleOutput($0) }
              )) {
                ForEach(SubtitleOutput.allCases, id: \.self) { output in
                  Text(strings.subtitleOutputName(output)).tag(output)
                }
              }
              .disabled(task.state != .ready)
            }

            if task.state == .merging {
              mergingProgressCard(strings: strings)
            } else if let transfer = TaskProgressPresentation(task: task, fraction: progress, transferredBytes: transferredBytes) {
              transferProgressCard(transfer, strings: strings)
            }

            LabeledContent(strings.source) {
              Text(task.sourceURL.absoluteString)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
            }

            if let targetPath = task.targetPath {
              LabeledContent(strings.savedFile) {
                Text(targetPath.path)
                  .multilineTextAlignment(.trailing)
                  .textSelection(.enabled)
              }
            }

            if task.state != .downloading, let speed = task.downloadSpeed {
              LabeledContent(strings.speed, value: speed)
            }

            if task.state != .downloading, let eta = task.estimatedTimeRemaining {
              LabeledContent(strings.timeRemaining, value: eta)
            }

            if let failureMessage = task.failureMessage {
              LabeledContent(strings.whatNeedsAttention) {
                Text(task.sourceURL.isInstagramPage && failureMessage.contains("429")
                  ? strings.text("common.instagramLimitedRequests429WaitAtLeastFiveMinutes")
                  : strings.text("common.downloadFailedPleaseRetry"))
                  .foregroundStyle(.red)
                  .multilineTextAlignment(.trailing)
                  .textSelection(.enabled)
              }
            }

            if let completedAt = task.completedAt {
              LabeledContent(strings.completed, value: completedAt.formatted(date: .abbreviated, time: .shortened))
            }

            if task.state == .ready, let notice = task.audioNotice {
              Label(strings.audioWarning(notice) + (task.outputMode == .audioOnly ? strings.text("common.switchToVideoMode") : ""), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
              Button(strings.downloadTitle(task), systemImage: "arrow.down.circle", action: onStartDownload)
                .disabled(!task.canStartMedia)
              Button(strings.cancel, systemImage: "xmark.circle", action: onCancel)
                .disabled(!task.state.canCancel)
              Button(strings.retry, systemImage: "arrow.clockwise", action: onRetry)
                .disabled(!task.state.canRetry)
              if task.state.isTerminal {
                Button(strings.deleteRecord, systemImage: "trash", role: .destructive, action: onDeleteRecord)
              }
              Button(strings.openInFinder, systemImage: "folder", action: onRevealInFinder)
                .disabled(!canRevealInFinder)
            }
            .buttonStyle(.bordered)
            if isRemote && task.state == .completed && !canRevealInFinder {
              Text(strings.text("common.checkFileSharingOnTheNodeAndMountIts"))
                .font(.caption).foregroundStyle(.secondary)
            }
          }
          .padding()
        }
        .navigationTitle(task.title ?? task.sourceURL.host(percentEncoded: false) ?? strings.download)
        .toolbar {
          ToolbarItem(placement: .navigation) {
            Button(strings.backToQueue, systemImage: "chevron.left", action: onBackToQueue)
          }
        }
      } else {
        ContentUnavailableView(
          strings.selectATask,
          systemImage: "arrow.down.circle",
          description: Text(strings.selectTaskDescription)
        )
      }
    }
  }

  private func subtitleSelectionLabel(for task: DownloadTask, strings: AppStrings) -> String {
    guard !task.selectedSubtitles.isEmpty else { return strings.noSubtitles }
    guard task.selectedSubtitles.count == 1, let subtitle = task.selectedSubtitles.first else {
      return strings.selectedSubtitleCount(task.selectedSubtitles.count)
    }
    return strings.subtitleLabel(subtitle)
  }

  @ViewBuilder
  private func thumbnail(for task: DownloadTask) -> some View {
    VideoThumbnail(task: task, placeholder: thumbnailPlaceholder)
      .frame(maxWidth: .infinity)
      .frame(height: 260)
      .clipShape(RoundedRectangle(cornerRadius: 14))
  }

  private var thumbnailPlaceholder: some View {
    RoundedRectangle(cornerRadius: 14)
      .fill(.quaternary)
      .overlay(Image(systemName: "video").font(.system(size: 42)).foregroundStyle(.secondary))
  }

  @ViewBuilder
  private func mergingProgressCard(strings: AppStrings) -> some View {
    HStack(spacing: 12) {
      ProgressView()
        .controlSize(.small)
      VStack(alignment: .leading, spacing: 3) {
        Text(strings.mergingMedia)
          .font(.headline)
      }
      Spacer()
    }
    .padding(14)
    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
  }

  @ViewBuilder
  private func transferProgressCard(_ transfer: TaskProgressPresentation, strings: AppStrings) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label(strings.downloadProgress, systemImage: "arrow.down.circle.fill")
          .font(.headline)
        Spacer()
        Text((transfer.fraction ?? 0).formatted(.percent.precision(.fractionLength(0))))
          .font(.headline.monospacedDigit())
      }

      ProgressView(value: transfer.fraction ?? 0)
        .progressViewStyle(.linear)
        .accessibilityLabel(strings.downloadProgress)
        .accessibilityValue((transfer.fraction ?? 0).formatted(.percent.precision(.fractionLength(0))))

      HStack(spacing: 16) {
        Label(transfer.speed ?? strings.calculatingSpeed, systemImage: "speedometer")
        Spacer()
        if let eta = transfer.eta, !eta.isEmpty {
          Label(eta, systemImage: "clock")
        }
      }
      .font(.callout.monospacedDigit())
      .foregroundStyle(.secondary)

      if let bytes = transfer.transferredBytes {
        Text(strings.downloadedBytes(bytes))
          .font(.callout.monospacedDigit())
          .foregroundStyle(.secondary)
      }
    }
    .padding(14)
    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
  }
}

private extension DownloadTaskState {
  var canCancel: Bool {
    return switch self {
    case .queued, .inspecting, .ready, .downloading, .merging: true
    case .completed, .failed, .cancelled: false
    }
  }

  var canRetry: Bool {
    return self == .failed || self == .cancelled
  }
}
