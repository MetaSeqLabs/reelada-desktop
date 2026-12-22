// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import ClipRayCore

extension FloatingBubbleEdge {
  func title(using strings: AppStrings) -> String {
    switch self {
    case .left: strings.leftEdge
    case .right: strings.rightEdge
    case .free: strings.rememberExactPosition
    }
  }
}

struct AppStrings: Sendable {
  let language: AppLanguage

  static let catalog = LanguageCatalog(bundle: Bundle.main.bundleURL.pathExtension == "app" ? .main : .module)
  func text(_ key: String, _ values: [String:String] = [:]) -> String {
    Self.catalog.text(key, language: language, values: values)
  }
  func websiteLabel(_ row: WebsiteAuthorizationSummary) -> String {
    let origin = switch row.source {
    case .chrome: text("common.nodeChrome")
    case .safari: text("common.nodeSafari")
    case .connected: text("common.clientSession")
    case .publicOnly: text("common.publicOnly")
    case .loginOnly: text("common.signInOnly")
    }
    let status = switch row.state {
    case .unchecked: text("common.unconfirmed")
    case .disabled: text("common.disabled")
    case .detected: text("common.sessionDetectedUnverified")
    case .verified: text("common.verified")
    case .loginRequired: text("common.signInRequired")
    case .expired: text("common.expired")
    case .challenge: text("common.verificationRequired")
    case .limited: text("common.rateLimitedRetryLater")
    case .unavailable: text("common.browserUnavailable")
    }
    return [row.site.name, origin, status].joined(separator: " · ")
  }

  func downloadTitle(_ task: DownloadTask?) -> String {
    task?.canStartMedia == true && task?.audioNotice != nil
      ? text("common.downloadWithoutAudioAnyway") : download
  }

  func audioWarning(_ notice: AudioNotice) -> String {
    switch notice {
    case .copyright: text("audio.copyright")
    case .originalSilent: text("audio.originalSilent")
    case .unknown: text("audio.unknown")
    }
  }

  var appLanguage: String { text("common.appLanguage") }
  func languageName(_ language: AppLanguage) -> String {
    language == .system ? text("common.system") : language.nativeName
  }

  var downloads: String { text("common.downloads") }
  var downloadDestinations: String { text("common.downloadLocations") }
  var newDownloadDestination: String { text("common.newLocation") }
  var hideNodeLocation: String { text("common.hideOnThisDevice") }
  var manageNodeLocations: String { text("common.manageVisibleLocations") }
  var allNodeLocationsHidden: String { text("common.allLocationsHidden") }
  var removeLocation: String { text("common.removeLocation") }
  func removeLocationTitle(_ name: String) -> String {
    text("common.removeNameFromDownloadLocations", ["name": String(describing: name)])
  }
  var removeLocationMessage: String {
    text("common.theFolderItsFilesAndExistingTasksWillBe")
  }
  var downloadDestination: String { text("common.saveTo") }
  var saveDownloadsTo: String { text("common.saveDownloadsTo") }
  var chooseFolder: String { text("common.chooseFolderPrompt") }
  func concurrentDownloads(_ count: Int) -> String { text("common.concurrentDownloadsCount", ["count": String(describing: count)]) }
  var concurrentDownloadsHint: String { text("common.chooseBetween1And8SimultaneousDownloads") }
  var general: String { text("common.general") }
  var showFloatingBubble: String { text("common.showFloatingBubble") }
  var browserSession: String { text("common.xBrowserSession") }
  var browserCookieSource: String { text("common.useLocalBrowserSession") }
  var browserCookieSourceHelp: String { text("common.xUsesTheSelectedBrowserInstagramTriesPublicAccess") }
  var useChromeYouTubeSession: String { text("common.useChromeYouTubeLoginSession") }
  var useChromeYouTubeSessionHelp: String { text("common.whenEnabledReeladaLetsYtDlpReadChromeS") }
  var useBrowserSessionsForNode: String { text("common.shareBrowserSessionsWithAnAccountNode") }
  var useBrowserSessionsForNodeHelp: String { text("common.reeladaExportsOnlyTheSelectedSystemBrowserDomainsAnd") }
  func browserCookieSourceName(_ source: BrowserCookieSource) -> String { switch source { case .none: text("common.off"); case .chrome: "Chrome"; case .safari: "Safari"; case .firefox: "Firefox" } }
  var floatingBubble: String { text("common.floatingBubble") }
  func bubbleSize(_ size: Int) -> String { text("common.bubbleSizeSizePt", ["size": String(describing: size)]) }
  var position: String { text("common.position") }
  var bubblePositionHelp: String { text("common.dragTheBubbleToSaveItsPositionEdgeModes") }
  var selectedFolderError: String { text("common.reeladaCouldNotUseTheSelectedFolder") }

  var leftEdge: String { text("common.leftEdge") }
  var rightEdge: String { text("common.rightEdge") }
  var rememberExactPosition: String { text("common.rememberExactPosition") }

  var tasks: String { text("common.tasks") }
  var nodeConnections: String { text("common.nodeConnections") }
  var peerConnectionProgress: String { text("common.tryingTheLocalNetworkThenADirectRemoteConnectionPrompt") }
  var peerDirectConnectionUnavailable: String { text("common.remoteDirectConnectionFailedReeladaWillNotRelayTasks") }
  var nodeBrowserLoginRequired: String { text("common.signInToYouTubeInTheNodeSSystem") }
  var nodeBrowserSessionExpired: String { text("common.theNodeSYouTubeBrowserSessionHasExpiredSign") }
  var nodeBrowserUnavailable: String { text("common.theNodeSYouTubeBrowserSessionIsUnavailable") }
  var nodeAuthorizationUnknown: String { text("common.theNodeRequiresYouTubeAuthorizationBeforeCreatingThisTask") }
  var connectedClientSessionUnavailable: String { text("common.thisNodeUsesTheConnectedDeviceSBrowserSession") }
  var browserSessionSharingFailed: String { text("common.theBrowserSessionCouldNotBeSynchronizedToThe") }
  var nodeOperationFailed: String { text("common.theNodeOperationCouldNotBeCompletedPleaseTry") }
  func websiteHint(_ row: WebsiteAuthorizationSummary) -> String {
    let title = websiteLabel(row)
    if row.state == .limited {
      guard let date = row.retryAfter else { return title }
      return title + " · " + date.formatted(date: .omitted, time: .standard)
    }
    if row.source == .connected {
      return title + text("common.checkTheClientBrowserAndUseTheSamePublic")
    }
    if [.loginRequired, .expired, .challenge, .unavailable].contains(row.state) {
      return title + text("common.checkWebsiteAuthorizationOnTheNode")
    }
    return title
  }

  func nodeAuthorizationSummary(_ status: NodeSiteAuthorizationStatus) -> String {
    let state: String
    if status.verificationRequired == true {
      state = text("common.youtubeRequiresHumanVerification")
    } else {
      state = sessionDescription(status)
    }
    switch status.policy {
    case .nodeBrowser:
      return text("common.youtubeNodeBrowserState", ["state": String(describing: state)])
    case .connectedClientSession:
      return text("common.youtubeConnectedDeviceSessionState", ["state": String(describing: state)])
    }
  }

  private func sessionDescription(_ status: NodeSiteAuthorizationStatus) -> String {
    switch status.state {
    case .unknown: return text("common.signInNotConfirmed")
    case .ready: return text("common.sessionDetectedNotVerified")
    case .needsBrowserLogin: return text("common.nodeBrowserLoginRequired")
    case .expired: return text("common.nodeBrowserSessionExpired")
    case .browserUnavailable: return text("common.nodeBrowserUnavailable")
    }
  }
  var allTasks: String { text("common.allTasks") }
  var downloading: String { text("common.downloading") }
  var queued: String { text("common.queued") }
  var completed: String { text("common.completed") }
  var failed: String { text("task.failed") }
  var cancelled: String { text("common.cancelled") }
  var inspectingLink: String { text("common.inspectingLink") }
  var ready: String { text("common.ready") }
  func downloadingProgress(_ progress: String) -> String { text("common.downloadingProgress", ["progress": String(describing: progress)]) }
  var mergingMedia: String { text("common.mergingAudioAndVideo") }
  func taskCount(_ count: Int) -> String { text("common.countTasks", ["count": String(describing: count)]) }

  var status: String { text("common.status") }
  var title: String { text("common.title") }
  var download: String { text("common.download") }
  var formatQuality: String { text("common.formatQuality") }
  var downloadOutputMode: String { text("common.downloadMode") }
  var mergedVideo: String { text("common.mergeVideoAndAudio") }
  var separateStreams: String { text("common.separateVideoAndAudio") }
  var audioOnly: String { text("common.audioOnly") }
  var audioOutputFormat: String { text("common.audioFormat") }
  func downloadOutputModeName(_ mode: DownloadOutputMode) -> String {
    switch mode {
    case .mergedVideo: mergedVideo
    case .separateStreams: separateStreams
    case .audioOnly: audioOnly
    }
  }
  func audioOutputFormatName(_ format: AudioOutputFormat) -> String {
    switch format {
    case .original: text("common.originalBestAudio")
    case .m4a: "M4A"
    case .mp3: "MP3"
    case .flac: "FLAC"
    }
  }
  var estimatedFileSize: String { text("common.estimatedSize") }
  var unknownFileSize: String { text("common.unavailable") }
  var audioTrack: String { text("common.audioTrack") }
  func audioTrackLabel(_ track: DownloadAudioTrack) -> String {
    let name = Locale(identifier: language.resolved.rawValue).localizedString(forIdentifier: track.languageCode) ?? track.languageCode
    return track.isOriginal ? text("common.nameOriginal", ["name": String(describing: name)]) : name
  }
  var subtitles: String { text("common.subtitles") }
  var noSubtitles: String { text("common.donTDownload") }
  func selectedSubtitleCount(_ count: Int) -> String { text("common.countSelected", ["count": String(describing: count)]) }
  func subtitleLabel(_ subtitle: DownloadSubtitle) -> String {
    let name = Locale(identifier: language.resolved.rawValue).localizedString(forIdentifier: subtitle.languageCode) ?? subtitle.label
    return subtitle.isAutomatic ? automaticSubtitle(name) : name
  }
  var subtitleOutput: String { text("common.subtitleOutput") }
  func subtitleOutputName(_ output: SubtitleOutput) -> String {
    switch output {
    case .embedded: text("common.embedInVideoRecommendedForInfuse")
    case .externalSRT: text("common.externalSRTFile")
    }
  }
  func automaticSubtitle(_ name: String) -> String { text("common.nameAutomatic", ["name": String(describing: name)]) }
  var downloadProgress: String { text("common.downloadProgress") }
  var calculatingSpeed: String { text("common.calculatingSpeedPrompt") }
  func downloadedBytes(_ bytes: Int64) -> String {
    text("common.downloadedSize", ["size": String(describing: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))])
  }
  var source: String { text("common.source") }
  var savedFile: String { text("common.savedFile") }
  var speed: String { text("common.speed") }
  var timeRemaining: String { text("common.timeRemaining") }
  var whatNeedsAttention: String { text("common.whatNeedsAttention") }
  var cancel: String { text("common.cancel") }
  var retry: String { text("common.retry") }
  var deleteRecord: String { text("common.deleteRecord") }
  var backToQueue: String { text("common.backToQueue") }
  var noTasksInCategory: String { text("common.noTasksInThisCategory") }
  var queueView: String { text("common.queueView") }
  var textListView: String { text("common.textOnly") }
  var smallThumbnailListView: String { text("common.smallThumbnails") }
  var largeThumbnailListView: String { text("common.largeThumbnails") }
  var openInFinder: String { text("common.openInFinder") }
  var selectATask: String { text("common.selectATask") }
  var selectTaskDescription: String { text("common.chooseADownloadFromTheSidebarOrAddA") }

  var addLink: String { text("common.addLink") }
  var addDownloadLink: String { text("common.addDownloadLink") }
  var addLinkInstructions: String { text("common.pasteThePublicVideoURLYouWantReeladaTo") }
  var videoLink: String { text("common.videoLink") }
  var formatIDPrompt: String { text("common.formatIDOptional") }
  var audioIDPrompt: String { text("common.audioTrackIDOptional") }
  var subtitleIDPrompt: String { text("common.subtitleIDsEGManualEnCommaSeparated") }
  var invalidVideoLink: String { text("common.enterASupportedHTTPSVideoPageURLYouTubeInstagram") }

  var settings: String { text("common.settings") }
  var openClipRay: String { text("common.openReelada") }
  var hideFloatingBubble: String { text("common.hideFloatingBubble") }
  var quitClipRay: String { text("common.quitReelada") }
  var noTargetFallback: String { text("common.noVideoWasRecognizedHereUseReeladaFromThe") }
  var moveOverVideoToDownload: String { text("common.moveOverAVideoToDownload") }
}

/// Presentation boundary for remote-node failures. Raw underlying errors are
/// intentionally never suitable for UI: they may contain paths, addresses,
/// account identifiers, or provider diagnostics.
func localizedNodeErrorMessage(_ error: Error?, using strings: AppStrings) -> String {
  guard let error else { return strings.nodeOperationFailed }
  switch error {
  case NodeConnectionStoreError.connectionLost:
    return strings.text("common.connectionLostCheckThatTheNodeIsOnline")
  case PeerTransportError.notConnected, NodeConnectionStoreError.notConnected:
    return strings.text("common.nodeNotConnectedItMayBeOffline")
  case let urlError as URLError where urlError.code == .timedOut:
    return strings.text("common.connectionTimedOutCheckThatTheNodeIsOnline")
  case let bind as POSIXError where bind.code == .EADDRINUSE:
    return strings.text("common.tcpPortBusy")
  case NodeConnectionStoreError.directConnectionUnavailable, PeerTransportError.directConnectionUnavailable:
    return strings.peerDirectConnectionUnavailable
  case NodeConnectionStoreError.nodeBrowserLoginRequired:
    return strings.nodeBrowserLoginRequired
  case NodeConnectionStoreError.connectedClientSessionUnavailable:
    return strings.connectedClientSessionUnavailable
  case NodeConnectionStoreError.configurationNotConfirmed:
    return strings.text("common.theNodeDidNotConfirmTheDownloadSettingsSelect")
  case let NodeClientError.siteAuthorizationRequired(status):
    switch status.state {
    case .expired: return strings.nodeBrowserSessionExpired
    case .browserUnavailable: return strings.nodeBrowserUnavailable
    case .unknown, .needsBrowserLogin, .ready: return strings.nodeAuthorizationUnknown
    }
  case is BrowserSessionProviderError:
    return strings.browserSessionSharingFailed
  default:
    return strings.nodeOperationFailed
  }
}
