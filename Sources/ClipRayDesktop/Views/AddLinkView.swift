// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import ClipRayCore

@MainActor
final class AddLinkSubmissionState: ObservableObject {
  @Published private(set) var isSubmitting = false
  @Published private(set) var error: Error?

  func submit(
    operation: @escaping @MainActor () async throws -> Void,
    onSuccess: @escaping @MainActor () -> Void
  ) async {
    guard !isSubmitting else { return }
    isSubmitting = true
    error = nil
    defer { isSubmitting = false }
    do {
      try await operation()
      onSuccess()
    } catch {
      self.error = error
    }
  }
}

@MainActor
struct AddLinkView: View {
  let language: AppLanguage
  let isRemoteMode: Bool
  let websiteSummaries: [WebsiteAuthorizationSummary]
  let onAdd: @MainActor @Sendable (URL, NodeTaskOptions) async throws -> Void
  let onSuccess: @MainActor @Sendable () -> Void

  @State private var link = ""
  @State private var validationError: AddLinkValidationError?
  @StateObject private var submission = AddLinkSubmissionState()
  @State private var outputMode: DownloadOutputMode = .mergedVideo
  @State private var selectedFormatID = ""
  @State private var selectedAudioTrackID = ""
  @State private var selectedSubtitleIDs = ""
  @State private var subtitleOutput: SubtitleOutput = .embedded

  var body: some View {
    let strings = AppStrings(language: language)

    VStack(alignment: .leading, spacing: 16) {
      Text(strings.addDownloadLink)
        .font(.title2)

      Text(strings.addLinkInstructions)
        .foregroundStyle(.secondary)

      TextField("https://…", text: $link)
        .textFieldStyle(.roundedBorder)
        .accessibilityLabel(strings.videoLink)
        .onSubmit(addLink)

      if isRemoteMode {
        authorizationHint(using: strings)
        Picker(strings.downloadOutputMode, selection: $outputMode) {
          ForEach(DownloadOutputMode.allCases) { mode in
            Text(strings.downloadOutputModeName(mode)).tag(mode)
          }
        }
        OptionField(prompt: strings.formatIDPrompt, text: $selectedFormatID)
        OptionField(prompt: strings.audioIDPrompt, text: $selectedAudioTrackID)
        OptionField(prompt: strings.subtitleIDPrompt, text: $selectedSubtitleIDs)
        if outputMode != .audioOnly {
          Picker(strings.subtitleOutput, selection: $subtitleOutput) {
            ForEach(SubtitleOutput.allCases, id: \.self) { output in
              Text(strings.subtitleOutputName(output)).tag(output)
            }
          }
        }
      }

      if let validationError {
        Text(validationError.message(using: strings))
          .font(.callout)
          .foregroundStyle(.red)
      }

      if let error = submission.error {
        Text(localizedNodeErrorMessage(error, using: strings))
          .font(.callout)
          .foregroundStyle(.red)
      }

      HStack {
        Spacer()
        Button(strings.cancel, role: .cancel, action: onSuccess)
          .disabled(submission.isSubmitting)
        Button(strings.addLink, action: addLink)
          .keyboardShortcut(.defaultAction)
          .disabled(submission.isSubmitting)
      }
    }
    .padding(24)
    .frame(width: 440)
  }

  @ViewBuilder
  private func authorizationHint(using strings: AppStrings) -> some View {
    if isRemoteMode, let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
       let site = WebsiteSite.match(url), let row = websiteSummaries.first(where: { $0.site == site }) {
      Text(strings.websiteHint(row))
        .font(.callout)
        .foregroundStyle([.limited, .challenge, .loginRequired, .expired, .unavailable].contains(row.state) ? Color.orange : Color.secondary)
    }
  }

  private func addLink() {
    let trimmedLink = link.trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      let url = URL(string: trimmedLink),
      (try? BridgeRequest(
        action: .download,
        sourceURL: url,
        pageURL: nil,
        screenPoint: nil
      ).validated()) != nil
    else {
      validationError = .unsupportedURL
      return
    }

    // Read the fields in the button action, before focus or sheet state can change.
    let options = NodeTaskOptions.fromFields(format: selectedFormatID, audio: selectedAudioTrackID,
      subtitles: selectedSubtitleIDs, mode: outputMode, subtitleOutput: subtitleOutput)
    validationError = nil
    Task {
      await submission.submit(
        operation: { try await onAdd(url, options) },
        onSuccess: onSuccess
      )
    }
  }
}

extension NodeTaskOptions {
  static func fromFields(format: String, audio: String, subtitles: String,
                         mode: DownloadOutputMode, subtitleOutput: SubtitleOutput) -> Self {
    Self(outputMode: mode, selectedFormatID: format.nilIfBlank, selectedAudioTrackID: audio.nilIfBlank,
         selectedSubtitleIDs: subtitles.split(whereSeparator: { $0 == "," || $0 == "，" })
           .compactMap { String($0).nilIfBlank }, subtitleOutput: subtitleOutput)
  }
}

// Programmatic accessibility edits need not generate a field-editor notification.
final class OptionTextField: NSTextField {
  var changed: ((String) -> Void)?

  override func textDidChange(_ notification: Notification) {
    super.textDidChange(notification)
    changed?(stringValue)
  }

  override func setAccessibilityValue(_ value: Any?) {
    super.setAccessibilityValue(value)
    guard let value = value as? String else { return }
    if stringValue != value { stringValue = value }
    changed?(value)
  }
}

private struct OptionField: NSViewRepresentable {
  let prompt: String
  @Binding var text: String

  func makeNSView(context: Context) -> OptionTextField {
    let field = OptionTextField()
    field.bezelStyle = .roundedBezel
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
  }

  func updateNSView(_ field: OptionTextField, context: Context) {
    field.placeholderString = prompt
    field.setAccessibilityLabel(prompt)
    field.changed = { if text != $0 { text = $0 } }
    if field.stringValue != text { field.stringValue = text }
  }
}

private extension String {
  var nilIfBlank: String? {
    let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

enum AddLinkValidationError {
  case unsupportedURL

  func message(using strings: AppStrings) -> String {
    switch self {
    case .unsupportedURL: strings.invalidVideoLink
    }
  }
}
