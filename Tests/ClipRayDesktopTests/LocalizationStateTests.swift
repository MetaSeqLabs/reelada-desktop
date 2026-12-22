// SPDX-License-Identifier: GPL-3.0-only
import AppKit
@testable import ClipRayCore
import XCTest
@testable import ClipRayDesktop

final class LocalizationStateTests: XCTestCase {
  @MainActor func testYouTubeConsentIsIndependentAndRevocable() throws {
    let suite = "community-test-" + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    store.settings.browserCookieSource = .safari
    let view = SettingsView(settings: store)
    XCTAssertFalse(view.youtubeConsent.wrappedValue)
    view.youtubeConsent.wrappedValue = true
    XCTAssertTrue(SettingsStore(defaults: defaults).browserPolicy.usesChromeYouTubeSession)
    XCTAssertEqual(store.browserPolicy.source, .safari)
    XCTAssertEqual(store.settings.browserCookieSource, .safari)
    view.youtubeConsent.wrappedValue = false
    XCTAssertFalse(store.browserPolicy.usesChromeYouTubeSession)
    XCTAssertFalse(SettingsStore(defaults: defaults).settings.useChromeYouTubeSession)
    XCTAssertEqual(store.settings.browserCookieSource, .safari)
  }

  @MainActor func testMenuActivationAndRebuild() {
    let app = NSApplication.shared
    let previous = app.mainMenu
    defer { app.mainMenu = previous }
    let parent = NSMenu()
    let item = parent.addItem(withTitle: "Window", action: nil, keyEquivalent: "")
    let menu = NSMenu(title: "Window")
    item.submenu = menu
    let command = menu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "")
    let document = menu.addItem(withTitle: "File", action: #selector(NSWindow.makeKeyAndOrderFront(_:)), keyEquivalent: "")
    app.mainMenu = parent
    let delegate = AppDelegate()
    for lang in AppLanguage.allCases where lang != .system {
      delegate.applyMenuLanguage(lang)
      command.title = "Minimize"
      delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
      delegate.menuWillOpen(menu)
      XCTAssertEqual(item.title, AppStrings(language: lang).text("desktop.menu.window"))
      XCTAssertEqual(command.title, AppStrings(language: lang).text("desktop.menu.minimize"))
      XCTAssertEqual(document.title, "File")
    }
  }

  func testMenuRoundTrip() throws {
    for language in AppLanguage.allCases where language != .system {
      let strings = AppStrings(language: language)
      for title in ["File","Window"] {
        let mapped = try XCTUnwrap(MenuLocalizationCatalog.topLevelTitle(for: title, language: language))
        XCTAssertEqual(MenuLocalizationCatalog.topLevelTitle(for: mapped, language: .english), title)
      }
      for title in ["Move & Resize", "Top Left", "Move to Display 2", "Paste", "Settings…", "Preferences…", "Delete"] {
        let mapped = try XCTUnwrap(MenuLocalizationCatalog.itemTitle(for: title, language: language))
        XCTAssertEqual(MenuLocalizationCatalog.itemTitle(for: mapped, language: .english), title)
      }
      XCTAssertNil(MenuLocalizationCatalog.itemTitle(for: "My Window", language: language))
      if language != .english {
        XCTAssertNotEqual(strings.formatIDPrompt, "Format ID (optional)")
        XCTAssertNotEqual(strings.invalidVideoLink, AppStrings(language: .english).invalidVideoLink)
      }
    }
  }

  func testMissingAudioEvidenceDoesNotAttributeSilenceToCopyrightOrOriginal() {
    let zh = AppStrings(language: .simplifiedChinese)
    XCTAssertTrue(zh.audioWarning(.unknown).contains("未提供具体原因"))
    XCTAssertTrue(zh.audioWarning(.originalSilent).contains("原视频"))
    XCTAssertTrue(zh.audioWarning(.copyright).contains("版权"))
    XCTAssertTrue(AppStrings(language: .english).audioWarning(.unknown).contains("did not specify"))
  }

  func testWebsiteChallengeIsNotRateLimit() {
    let row = WebsiteAuthorizationSummary(site: .instagram, source: .safari, state: .challenge)
    let text = AppStrings(language: .simplifiedChinese).websiteHint(row)
    XCTAssertTrue(text.contains("人工验证"))
    XCTAssertFalse(text.contains("YouTube"))
    XCTAssertTrue(AppStrings(language: .english).websiteHint(row).contains("Safari"))
  }

  func testChineseMenuCatalogCoversDynamicWindowLayoutMenu() {
    let expected: [String: String] = [
      "Halves": "两等分", "Quarters": "四等分", "Arrange": "排列",
      "Left": "左侧", "Right": "右侧", "Top": "顶部", "Bottom": "底部",
      "Top Left": "左上", "Bottom Right": "右下", "Left & Right": "左与右",
      "Return to Previous Size": "恢复之前大小", "Left of Screen": "屏幕左侧"
    ]

    for (english, chinese) in expected {
      XCTAssertEqual(
        MenuLocalizationCatalog.itemTitle(for: english, language: .simplifiedChinese),
        chinese,
        english
      )
    }
  }

  func testMenuCatalogReversesDynamicWindowLayoutLabels() {
    XCTAssertEqual(
      MenuLocalizationCatalog.itemTitle(for: "四等分", language: .english),
      "Quarters"
    )
    XCTAssertEqual(
      MenuLocalizationCatalog.topLevelTitle(for: "窗口", language: .english),
      "Window"
    )
  }

  func testChineseOutputModeStrings() {
    let strings = AppStrings(language: .simplifiedChinese)

    XCTAssertEqual(strings.downloadOutputMode, "下载方式")
    XCTAssertEqual(strings.mergedVideo, "合并为单个视频")
    XCTAssertEqual(strings.audioOnly, "仅下载音频")
    XCTAssertEqual(strings.audioOutputFormat, "音频格式")
  }

  func testChineseNodeConnectionLabelRemovesTheRetiredPairingFlow() {
    XCTAssertEqual(AppStrings(language: .simplifiedChinese).nodeConnections, "节点连接")
  }

  func testDirectFailureStatesNoServerRelay() {
    let strings = AppStrings(language: .simplifiedChinese)

    XCTAssertEqual(strings.peerDirectConnectionUnavailable, "远程直连失败；Reelada 不会通过服务器转发任务。")
  }

  func testNodeAuthorizationCatalogUsesSelectedLanguage() {
    let status = NodeSiteAuthorizationStatus(
      site: .youTube, policy: .nodeBrowser, state: .needsBrowserLogin, checkedAt: nil
    )
    XCTAssertEqual(
      AppStrings(language: .english).nodeAuthorizationSummary(status),
      "YouTube · Node browser · Node browser login required"
    )
    XCTAssertEqual(
      AppStrings(language: .simplifiedChinese).nodeAuthorizationSummary(status),
      "YouTube · 节点浏览器 · 需要在节点浏览器登录"
    )
    XCTAssertEqual(
      AppStrings(language: .simplifiedChinese).nodeBrowserLoginRequired,
      "创建任务前，请先在节点本机系统浏览器中登录 YouTube。"
    )
  }

  func testUnknownNodeErrorUsesLocalizedSafeCopyWithoutDiagnosticDetails() {
    let diagnostic = SensitiveNodeError(
      description: "cookie=SID=fake email=owner@example.com path=/Users/fixture/Downloads ip=192.0.2.10"
    )
    let english = localizedNodeErrorMessage(diagnostic, using: AppStrings(language: .english))
    let chinese = localizedNodeErrorMessage(diagnostic, using: AppStrings(language: .simplifiedChinese))

    XCTAssertEqual(english, "The Node operation could not be completed. Please try again.")
    XCTAssertEqual(chinese, "节点操作未完成，请重试。")
    XCTAssertFalse(english.contains("cookie"))
    XCTAssertFalse(english.contains("owner@example.com"))
    XCTAssertFalse(chinese.contains("/Users/fixture"))
    XCTAssertFalse(chinese.contains("192.0.2.10"))
  }

  func testNodePickerAndRemoteDestinationErrorsShareSafeLocalizedFallback() {
    let diagnostic = SensitiveNodeError(
      description: "decoder cookie=fake@example.com path=/private/tmp/node ip=192.0.2.20"
    )
    let strings = AppStrings(language: .simplifiedChinese)

    // Both visible Node surfaces call this same presentation boundary.
    XCTAssertEqual(localizedNodeErrorMessage(diagnostic, using: strings), strings.nodeOperationFailed)
    XCTAssertFalse(localizedNodeErrorMessage(diagnostic, using: strings).contains("fake@example.com"))
    XCTAssertFalse(localizedNodeErrorMessage(diagnostic, using: strings).contains("/private/tmp/node"))
    XCTAssertFalse(localizedNodeErrorMessage(diagnostic, using: strings).contains("192.0.2.20"))
  }
  func testChineseDownloadDestinationLabelsAreLocalized() {
    let strings = AppStrings(language: .simplifiedChinese)

    XCTAssertEqual(strings.downloadDestinations, "下载位置")
    XCTAssertEqual(strings.newDownloadDestination, "新建位置")
    XCTAssertEqual(strings.downloadDestination, "存放位置")
  }

  func testNewDestinationSelectionSetsItAsTheActiveLocation() {
    let previous = DownloadDestination(name: "Downloads", directoryURL: URL(fileURLWithPath: "/tmp/Downloads"))
    var settings = AppSettings(destinations: [previous], selectedDestinationID: previous.id)

    settings.addDestination(directoryURL: URL(fileURLWithPath: "/tmp/ClipRay-Media"))

    XCTAssertEqual(settings.resolvedDestination.directoryURL.path, "/tmp/ClipRay-Media")
  }

  func testChineseSubtitleLabelsUseLocalizedLanguageNames() {
    let strings = AppStrings(language: .simplifiedChinese)
    let english = DownloadSubtitle(id: "manual:en", languageCode: "en", label: "English", isAutomatic: false)
    let japaneseAutomatic = DownloadSubtitle(id: "automatic:ja", languageCode: "ja", label: "Japanese", isAutomatic: true)

    XCTAssertEqual(strings.subtitleLabel(english), "英语")
    XCTAssertEqual(strings.subtitleLabel(japaneseAutomatic), "日语（自动生成）")
    XCTAssertEqual(strings.selectedSubtitleCount(2), "已选 2 种")
  }

  func testUnsupportedLinkValidationRelocalizesWhenTheAppLanguageChanges() {
    let validation: AddLinkValidationError = .unsupportedURL

    XCTAssertEqual(
      validation.message(using: AppStrings(language: .english)),
      "Enter a supported HTTPS video page URL (YouTube, Instagram, X, Twitter, or Pornhub)."
    )
    XCTAssertEqual(
      validation.message(using: AppStrings(language: .simplifiedChinese)),
      "请输入受支持的 HTTPS 视频页面链接（YouTube、Instagram、X、Twitter 或 Pornhub）。"
    )
  }

  func testDeleteRecordActionUsesTheSelectedLanguage() {
    XCTAssertEqual(AppStrings(language: .english).deleteRecord, "Delete Record")
    XCTAssertEqual(AppStrings(language: .simplifiedChinese).deleteRecord, "删除记录")
  }

  func testQueueNavigationUsesTheSelectedLanguage() {
    XCTAssertEqual(AppStrings(language: .english).backToQueue, "Back to Queue")
    XCTAssertEqual(AppStrings(language: .simplifiedChinese).backToQueue, "返回队列")
    XCTAssertEqual(AppStrings(language: .english).noTasksInCategory, "No tasks in this category")
    XCTAssertEqual(AppStrings(language: .simplifiedChinese).noTasksInCategory, "此分类中没有任务")
  }

  func testAudioTrackControlRemainsVisibleForASingleOriginalTrack() {
    let task = DownloadTask(
      sourceURL: URL(string: "https://www.youtube.com/watch?v=single-audio")!,
      availableAudioTracks: [
        DownloadAudioTrack(id: "140", languageCode: "en-US", isOriginal: true),
      ]
    )

    XCTAssertTrue(task.shouldShowAudioTrackControl)
  }
}

private struct SensitiveNodeError: Error, LocalizedError {
  let description: String
  var errorDescription: String? { description }
}
