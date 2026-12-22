// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ClipRayCore

struct NodeProtocolWebsiteTests {
  @Test func testAudioNoticeSnapshot() throws {
    var task = DownloadTask(sourceURL: URL(string:"https://www.instagram.com/reel/video/")!)
    for state in [DownloadTaskState.ready, .completed] {
      task.state = state
      task.audioNotice = .copyright
      let data = try JSONEncoder().encode(NodeTaskProjection.snapshot(from: task, shareRoot:nil))
      let row = try JSONDecoder().decode(NodeTaskSnapshot.self, from:data)
      #expect(row.audioNotice == .copyright)
      task.audioNotice = nil
      let old = try JSONEncoder().encode(NodeTaskProjection.snapshot(from: task, shareRoot:nil))
      #expect(try JSONDecoder().decode(NodeTaskSnapshot.self, from:old).audioNotice == nil)
    }
  }
  let descriptor = NodeDescriptor(id: UUID(), name: "Test", version: "1")
  @Test func legacyStatusRoundTrip() throws {
    struct Legacy: Decodable { let siteAuthorizations: [NodeSiteAuthorizationStatus] }
    let legacy = NodeSiteAuthorizationStatus(site: .youTube, policy: .nodeBrowser, state: .unknown, checkedAt: nil)
    let old = try JSONEncoder().encode(NodeStatusResponse(descriptor: descriptor, siteAuthorizations: [legacy]))
    #expect(try JSONDecoder().decode(NodeStatusResponse.self, from: old).websiteAuthorizationSummaries == nil)
    let new = try JSONEncoder().encode(NodeStatusResponse(descriptor: descriptor, siteAuthorizations: [legacy],
      websiteAuthorizationSummaries: [.init(site: .x, source: .publicOnly, state: .disabled)]))
    #expect(try JSONDecoder().decode(Legacy.self, from: new).siteAuthorizations == [legacy])
  }

  @Test func unknownSiteAndState() throws {
    let data = try JSONEncoder().encode(NodeStatusResponse(descriptor: descriptor))
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object["websiteAuthorizationSummaries"] = ["future", "x", "instagram"].map {
      ["site": $0, "source": "safari", "state": $0 == "x" ? "future" : "unchecked"]
    }
    let result = try JSONDecoder().decode(NodeStatusResponse.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(result.websiteAuthorizationSummaries?.map(\.site) == [.instagram])
  }

  @Test func redactedStatus() throws {
    let data = try JSONEncoder().encode(WebsiteAuthorizationSummary(site: .instagram, source: .safari,
      state: .limited, checkedAt: .now, retryAfter: .now))
    let row = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(row.keys) == ["site", "source", "state", "checkedAt", "retryAfter"])
  }
}

@Test func snapshotDoesNotExposeAbsoluteNodePaths() throws {
  let task = DownloadTask(
    sourceURL: URL(string: "https://example.com/v")!,
    targetPath: URL(fileURLWithPath: "/Volumes/Media/Film/a.mp4")
  )

  let snapshot = NodeTaskProjection.snapshot(
    from: task,
    shareRoot: URL(fileURLWithPath: "/Volumes/Media")
  )

  #expect(snapshot.outputRelativePath == "Film/a.mp4")
  #expect(snapshot.outputRelativePath?.contains("/Volumes") == false)
  let encoded = try String(decoding: JSONEncoder().encode(snapshot), as: UTF8.self)
  #expect(encoded.contains("/Volumes/Media") == false)
}

@Test func snapshotOmitsOutputOutsideConfiguredShareRoot() {
  let task = DownloadTask(
    sourceURL: URL(string: "https://example.com/v")!,
    targetPath: URL(fileURLWithPath: "/private/Film/a.mp4")
  )

  let snapshot = NodeTaskProjection.snapshot(
    from: task,
    shareRoot: URL(fileURLWithPath: "/Volumes/Media")
  )

  #expect(snapshot.outputRelativePath == nil)
}

@Test func createRequestRoundTripsSelectedOptions() throws {
  let request = try CreateNodeTaskRequest(
    sourceURL: URL(string: "https://example.com/v")!,
    destinationID: UUID(),
    outputMode: .audioOnly,
    selectedFormatID: nil,
    selectedAudioTrackID: "en",
    selectedSubtitleIDs: [],
    subtitleOutput: .externalSRT
  )

  #expect(try JSONDecoder().decode(CreateNodeTaskRequest.self, from: JSONEncoder().encode(request)) == request)
}

@Test func taskActionRejectsUnknownWireValue() {
  let data = Data(#"{"action":"downloadEverything"}"#.utf8)

  #expect(throws: (any Error).self) {
    try JSONDecoder().decode(NodeTaskActionRequest.self, from: data)
  }
}

@Test func taskActionRoundTripsKnownWireValue() throws {
  let request = NodeTaskActionRequest(action: .retry)

  #expect(try JSONDecoder().decode(NodeTaskActionRequest.self, from: JSONEncoder().encode(request)) == request)
}

@Test func statusResponseRoundTripsDefaultDestinationIdentifierWithoutPathData() throws {
  let descriptor = NodeDescriptor(id: UUID(), name: "Mac mini", version: "1.0")
  let destinationID = UUID()
  let response = NodeStatusResponse(descriptor: descriptor, defaultDestinationID: destinationID)

  let encoded = try JSONEncoder().encode(response)
  let decoded = try JSONDecoder().decode(NodeStatusResponse.self, from: encoded)

  #expect(decoded == response)
  #expect(String(decoding: encoded, as: UTF8.self).contains(destinationID.uuidString))
  #expect(String(decoding: encoded, as: UTF8.self).contains("/Volumes") == false)
}

@Test func legacyStatusResponseWithoutDestinationIdentifierStillDecodes() throws {
  let descriptor = NodeDescriptor(id: UUID(), name: "Mac mini", version: "1.0")
  let legacyData = try JSONEncoder().encode(["descriptor": descriptor])

  let status = try JSONDecoder().decode(NodeStatusResponse.self, from: legacyData)

  #expect(status.descriptor == descriptor)
  #expect(status.defaultDestinationID == nil)
}

@Test func statusResponsePublishesNamedDestinationsWithoutFilesystemPaths() throws {
  let descriptor = NodeDescriptor(id: UUID(), name: "Mac mini", version: "1.0")
  let destination = NodeDestination(id: UUID(), name: "Movies")
  let response = NodeStatusResponse(
    descriptor: descriptor,
    defaultDestinationID: destination.id,
    destinations: [destination]
  )

  let encoded = try JSONEncoder().encode(response)
  let decoded = try JSONDecoder().decode(NodeStatusResponse.self, from: encoded)

  #expect(decoded.destinations == [destination])
  #expect(String(decoding: encoded, as: UTF8.self).contains("/Users") == false)
}

@Test func createDestinationRequestRejectsFilesystemTraversal() {
  #expect(throws: NodeProtocolValidationError.invalidDestinationName) {
    try CreateNodeDestinationRequest(name: "../private")
  }
}

@Test func nodeDirectoryBrowserDTOsRoundTripWithoutFilesystemPaths() throws {
  let root = NodeDirectoryEntry(id: UUID(), name: "Media Disk", parentID: nil, isDirectory: true)
  let child = NodeDirectoryEntry(id: UUID(), name: "Films", parentID: root.id, isDirectory: true)
  let response = NodeDirectoryListing(parentID: root.id, entries: [child])

  let encoded = try JSONEncoder().encode(response)
  let decoded = try JSONDecoder().decode(NodeDirectoryListing.self, from: encoded)

  #expect(decoded == response)
  let wire = String(decoding: encoded, as: UTF8.self)
  #expect(wire.contains("/Volumes") == false)
  #expect(wire.contains("/Users") == false)
}

@Test func nodeTaskSnapshotCarriesOnlyOpaqueDestinationID() throws {
  let destinationID = UUID()
  let snapshot = NodeTaskSnapshot(
    id: UUID(), sourceURL: URL(string: "https://example.com/video")!, state: .queued,
    title: nil, selectedFormatID: nil, progress: nil, downloadSpeed: nil,
    failureMessage: nil, outputRelativePath: nil, destinationID: destinationID
  )
  let encoded = try JSONEncoder().encode(snapshot)
  #expect(try JSONDecoder().decode(NodeTaskSnapshot.self, from: encoded).destinationID == destinationID)
  #expect(String(decoding: encoded, as: UTF8.self).contains("/Users") == false)
}

@Test func createNodeDirectoryRequestRejectsTraversalAndAbsoluteNames() {
  for name in ["../private", "/Volumes/Media", "folder/subfolder", "folder\\subfolder", ".", ".."] {
    #expect(throws: NodeProtocolValidationError.invalidDirectoryName) {
      try CreateNodeDirectoryRequest(parentID: UUID(), name: name)
    }
  }
}

@Test func activeTransferOmitsUnselectableCatalogs() {
  let task = DownloadTask(sourceURL: URL(string: "https://example.com/video")!, state: .downloading,
    availableSubtitles: (0..<158).map { DownloadSubtitle(id: String($0), languageCode: "en", label: "English", isAutomatic: false) },
    selectedSubtitleIDs: ["1"])
  let row = NodeTaskProjection.snapshot(from: task, progress: 0.6, shareRoot: nil)
  #expect(row.availableSubtitles.count == 1)
  #expect(row.progress == 0.6)
}

@Test func finishedPeerTasksKeepOnlySelectedMediaOptions() {
  var task = DownloadTask(
    sourceURL: URL(string: "https://example.com/video")!,
    state: .completed,
    availableFormats: ["137", "400"].map { DownloadFormat(id: $0, label: $0, fileExtension: "mp4") },
    selectedFormatID: "400",
    availableAudioTracks: ["en", "es"].map { DownloadAudioTrack(id: $0, languageCode: $0, isOriginal: true) },
    selectedAudioTrackID: "en",
    availableSubtitles: ["en", "de", "fr"].map { DownloadSubtitle(id: $0, languageCode: $0, label: $0, isAutomatic: false) },
    selectedSubtitleIDs: ["en", "fr"]
  )
  for state in [DownloadTaskState.completed, .cancelled, .failed] {
    task.state = state
    let snapshot = NodeTaskProjection.snapshot(from: task, shareRoot: nil)
    #expect(snapshot.availableFormats.map(\.id) == ["400"])
    #expect(snapshot.availableAudioTracks.map(\.id) == ["en"])
    #expect(snapshot.availableSubtitles.map(\.id) == ["en", "fr"])
  }
  task.state = .ready
  #expect(NodeTaskProjection.snapshot(from: task, shareRoot: nil).availableSubtitles.count == 3)
}

@Test func snapshotProjectsSafeRemoteConfigurationMetadata() {
  let task = DownloadTask(
    sourceURL: URL(string: "https://example.com/video")!,
    state: .ready,
    availableFormats: [DownloadFormat(id: "137", label: "1080p MP4", fileExtension: "mp4")],
    selectedFormatID: "137",
    availableAudioTracks: [DownloadAudioTrack(id: "en", languageCode: "en", isOriginal: true)],
    selectedAudioTrackID: "en",
    availableSubtitles: [DownloadSubtitle(id: "zh", languageCode: "zh-Hans", label: "Chinese", isAutomatic: false)],
    selectedSubtitleIDs: ["zh"],
    subtitleOutput: .externalSRT,
    outputMode: .separateStreams,
    audioOutputFormat: .flac
  )

  let snapshot = NodeTaskProjection.snapshot(from: task, shareRoot: nil)

  #expect(snapshot.outputMode == .separateStreams)
  #expect(snapshot.audioOutputFormat == .flac)
  #expect(snapshot.availableFormats.map(\.id) == ["137"])
  #expect(snapshot.selectedAudioTrackID == "en")
  #expect(snapshot.availableSubtitles.map(\.id) == ["zh"])
  #expect(snapshot.selectedSubtitleIDs == ["zh"])
  #expect(snapshot.subtitleOutput == .externalSRT)
}

@Test func snapshotPreservesRemoteAudioOutputFormat() throws {
  let taskID = UUID().uuidString
  let data = Data(#"{"id":"\#(taskID)","sourceURL":"https://example.com/video","state":"ready","title":null,"selectedFormatID":null,"progress":null,"downloadSpeed":null,"failureMessage":null,"outputRelativePath":null,"audioOutputFormat":"mp3"}"#.utf8)

  let snapshot = try JSONDecoder().decode(NodeTaskSnapshot.self, from: data)

  let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
  #expect(encoded.contains(#""audioOutputFormat":"mp3""#))
}

@Test func configurationRequestRoundTripsAllRemoteTaskSelections() throws {
  let request = NodeTaskConfiguration(
    outputMode: .audioOnly,
    audioOutputFormat: .mp3,
    selectedFormatID: "251",
    selectedAudioTrackID: "en",
    selectedSubtitleIDs: ["zh-Hans"],
    subtitleOutput: .externalSRT
  )

  #expect(try JSONDecoder().decode(NodeTaskConfiguration.self, from: JSONEncoder().encode(request)) == request)
}

@Test func legacyCreateRequestDefaultsSubtitleOutput() throws {
  let destinationID = UUID().uuidString
  let data = Data(#"{"sourceURL":"https://example.com/video","destinationID":"\#(destinationID)","outputMode":"mergedVideo","selectedFormatID":null,"selectedAudioTrackID":null,"selectedSubtitleIDs":[]}"#.utf8)

  let request = try JSONDecoder().decode(CreateNodeTaskRequest.self, from: data)

  #expect(request.subtitleOutput == .embedded)
}

@Test func snapshotRedactsAbsolutePathsFromFailureMessage() throws {
  let privatePath = "/Volumes/Media/private.mp4"
  let task = DownloadTask(
    sourceURL: URL(string: "https://example.com/v")!,
    failureMessage: "Could not write \(privatePath)"
  )

  let snapshot = NodeTaskProjection.snapshot(from: task, shareRoot: nil)
  let encoded = try String(decoding: JSONEncoder().encode(snapshot), as: UTF8.self)

  #expect(snapshot.failureMessage?.contains(privatePath) == false)
  #expect(encoded.contains(privatePath) == false)
}

@Test func snapshotRedactsCompleteAbsolutePathsContainingSpacesWithoutChangingHTTPSURLs() {
  let publicURL = "https://example.com/media/video.mp4"
  let privatePath = "/Volumes/Media Library/Private Clips/video file.mp4"
  let task = DownloadTask(
    sourceURL: URL(string: "https://example.com/v")!,
    failureMessage: "Download failed for \(publicURL) while writing \(privatePath)"
  )

  let snapshot = NodeTaskProjection.snapshot(from: task, shareRoot: nil)

  #expect(snapshot.failureMessage?.contains(publicURL) == true)
  #expect(snapshot.failureMessage?.contains(privatePath) == false)
  #expect(snapshot.failureMessage?.contains("Media Library") == false)
  #expect(snapshot.failureMessage?.contains("video file.mp4") == false)
}

@Test func snapshotPreservesHTTPSURLsInFailureMessage() {
  let message = "Download failed for https://example.com/video: HTTP 403"
  let task = DownloadTask(
    sourceURL: URL(string: "https://example.com/v")!,
    failureMessage: message
  )

  let snapshot = NodeTaskProjection.snapshot(from: task, shareRoot: nil)

  #expect(snapshot.failureMessage == message)
}

@Test func snapshotRedactsFileURLAndDoubleSlashPathVariants() throws {
  let privateLocations = [
    "file:///Users/node/private.mp4",
    "file://localhost/Users/node/private.mp4",
    "file:/Users/node/private.mp4",
    "//Volumes/Media/private.mp4"
  ]

  for privateLocation in privateLocations {
    let task = DownloadTask(
      sourceURL: URL(string: "https://example.com/v")!,
      failureMessage: "Could not write \(privateLocation)"
    )

    let snapshot = NodeTaskProjection.snapshot(from: task, shareRoot: nil)
    let encoded = try String(decoding: JSONEncoder().encode(snapshot), as: UTF8.self)

    #expect(snapshot.failureMessage?.contains(privateLocation) == false)
    #expect(encoded.contains(privateLocation) == false)
  }
}

@Test func snapshotSuppressesFileSourceURL() throws {
  let privatePath = "/Users/node/secret.mov"
  let task = DownloadTask(sourceURL: URL(fileURLWithPath: privatePath))

  let snapshot = NodeTaskProjection.snapshot(from: task, shareRoot: nil)
  let encoded = try String(decoding: JSONEncoder().encode(snapshot), as: UTF8.self)

  #expect(snapshot.sourceURL == nil)
  #expect(encoded.contains(privatePath) == false)
}

@Test func snapshotSuppressesFileSourceURLDuringDecoding() throws {
  let privatePath = "/Users/node/secret.mov"
  let data = Data(#"{"id":"00000000-0000-0000-0000-000000000001","sourceURL":"file:///Users/node/secret.mov","state":"queued","title":null,"selectedFormatID":null,"progress":null,"downloadSpeed":null,"failureMessage":null,"outputRelativePath":null}"#.utf8)

  let snapshot = try JSONDecoder().decode(NodeTaskSnapshot.self, from: data)
  let encoded = try String(decoding: JSONEncoder().encode(snapshot), as: UTF8.self)

  #expect(snapshot.sourceURL == nil)
  #expect(encoded.contains(privatePath) == false)
}

@Test func createRequestRejectsFileSourceURLDuringDecoding() {
  let destinationID = UUID().uuidString
  let data = Data(#"{"sourceURL":"file:///Users/node/secret.mov","destinationID":"\#(destinationID)","outputMode":"mergedVideo","selectedFormatID":null,"selectedAudioTrackID":null,"selectedSubtitleIDs":[]}"#.utf8)

  #expect(throws: (any Error).self) {
    try JSONDecoder().decode(CreateNodeTaskRequest.self, from: data)
  }
}
