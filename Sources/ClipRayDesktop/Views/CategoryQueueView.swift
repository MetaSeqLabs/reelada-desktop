// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import ClipRayCore

@MainActor
struct CategoryQueueView: View {
  let title: String
  let emptySystemImage: String
  let tasks: [DownloadTask]
  let progressByTaskID: [DownloadTask.ID: Double]
  let language: AppLanguage
  let onSelectTask: (DownloadTask.ID) -> Void
  @AppStorage("queueViewMode") private var queueViewModeRawValue = QueueViewMode.text.rawValue

  private var strings: AppStrings { AppStrings(language: language) }
  private var queueViewMode: QueueViewMode { QueueViewMode(rawValue: queueViewModeRawValue) ?? .text }

  var body: some View {
    Group {
      if tasks.isEmpty {
        ContentUnavailableView(strings.noTasksInCategory, systemImage: emptySystemImage, description: Text(title))
      } else {
        List(tasks) { task in
          Button { onSelectTask(task.id) } label: {
            QueueTaskRow(
              task: task,
              progress: progressByTaskID[task.id],
              language: language,
              viewMode: queueViewMode
            )
          }
          .buttonStyle(.plain)
        }
        .listStyle(.inset)
      }
    }
    .navigationTitle(title)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Picker(strings.queueView, selection: $queueViewModeRawValue) {
            ForEach(QueueViewMode.allCases) { mode in
              Label(mode.title(using: strings), systemImage: mode.systemImage)
                .tag(mode.rawValue)
            }
          }
        } label: {
          Label(strings.queueView, systemImage: queueViewMode.systemImage)
        }
        .help(strings.queueView)
      }
    }
  }
}

private struct QueueTaskRow: View {
  let task: DownloadTask
  let progress: Double?
  let language: AppLanguage
  let viewMode: QueueViewMode

  private var strings: AppStrings { AppStrings(language: language) }

  private var thumbnailSize: CGSize? {
    switch viewMode {
    case .text: nil
    case .smallThumbnail: CGSize(width: 96, height: 54)
    case .largeThumbnail: CGSize(width: 200, height: 112)
    }
  }

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      if let thumbnailSize {
        thumbnail
          .frame(width: thumbnailSize.width, height: thumbnailSize.height)
          .clipShape(RoundedRectangle(cornerRadius: 7))
      }

      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Label(task.state.title(language: language, progress: progress), systemImage: task.state.systemImage)
            .foregroundStyle(task.state.tint)
          Spacer()
          Text(task.sourceURL.host(percentEncoded: false) ?? task.sourceURL.absoluteString)
            .foregroundStyle(.secondary)
        }
        Text(task.title ?? task.sourceURL.absoluteString)
          .font(.headline)
          .lineLimit(viewMode == .largeThumbnail ? 3 : 2)
        if viewMode != .text {
          Text(fileSizeDescription)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if let progress, task.state == .downloading {
          ProgressView(value: progress)
        }
      }
    }
    .padding(.vertical, viewMode == .largeThumbnail ? 8 : 4)
  }

  private var fileSizeDescription: String {
    guard let estimatedFileSize = task.selectedFormat?.estimatedFileSize else {
      return strings.unknownFileSize
    }
    let formattedSize = ByteCountFormatter.string(fromByteCount: estimatedFileSize, countStyle: .file)
    return "\(strings.estimatedFileSize) \(formattedSize)"
  }

  @ViewBuilder
  private var thumbnail: some View {
    VideoThumbnail(task: task, placeholder: thumbnailPlaceholder)
  }

  private var thumbnailPlaceholder: some View {
    RoundedRectangle(cornerRadius: 7)
      .fill(.quaternary)
      .overlay {
        Image(systemName: "video")
          .foregroundStyle(.secondary)
      }
  }
}
