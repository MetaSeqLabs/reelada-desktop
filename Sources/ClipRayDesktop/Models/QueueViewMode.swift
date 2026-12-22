// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import ClipRayCore

enum QueueViewMode: String, CaseIterable, Identifiable, Sendable {
  case text
  case smallThumbnail
  case largeThumbnail

  var id: Self { self }

  var systemImage: String {
    switch self {
    case .text: "list.bullet"
    case .smallThumbnail: "rectangle.lefthalf.inset.filled"
    case .largeThumbnail: "rectangle.inset.filled"
    }
  }

  func title(using strings: AppStrings) -> String {
    switch self {
    case .text: strings.textListView
    case .smallThumbnail: strings.smallThumbnailListView
    case .largeThumbnail: strings.largeThumbnailListView
    }
  }
}
