// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import AppKit
import ClipRayCore
@testable import ClipRayDesktop

@MainActor
final class AddLinkSubmissionStateTests: XCTestCase {
  func testRemoteFieldsSubmitEvenWithoutKeyboardFocus() async throws {
    _ = NSApplication.shared
    let fields = (0..<3).map { _ in OptionTextField() }
    var values = ["", "", ""]
    for (index, field) in fields.enumerated() {
      field.changed = { values[index] = $0 }
      field.setAccessibilityValue([" 136 ", "140-drc", "manual:en， automatic:zh-Hans, "][index])
    }
    let options = NodeTaskOptions.fromFields(format: values[0], audio: values[1], subtitles: values[2],
      mode: .mergedVideo, subtitleOutput: .embedded)
    XCTAssertEqual(options.selectedFormatID, "136")
    XCTAssertEqual(options.selectedAudioTrackID, "140-drc")
    XCTAssertEqual(options.selectedSubtitleIDs, ["manual:en", "automatic:zh-Hans"])
    fields[0].setAccessibilityValue("")
    XCTAssertEqual(values[0], "")
  }

  func testSuccessfulSubmissionRunsOnceAndRequestsSheetClosure() async {
    let state = AddLinkSubmissionState()
    let recorder = SubmissionRecorder()

    let first = Task { @MainActor in await state.submit(
      operation: {
        recorder.submissions += 1
        try await Task.sleep(for: .milliseconds(20))
      },
      onSuccess: { recorder.closeRequests += 1 }
    ) }
    while !state.isSubmitting { await Task.yield() }
    await state.submit(
      operation: { recorder.submissions += 1 },
      onSuccess: { recorder.closeRequests += 1 }
    )
    await first.value

    XCTAssertEqual(recorder.submissions, 1)
    XCTAssertEqual(recorder.closeRequests, 1)
    XCTAssertFalse(state.isSubmitting)
    XCTAssertNil(state.error)
  }
}

@MainActor
private final class SubmissionRecorder {
  var submissions = 0
  var closeRequests = 0
}
