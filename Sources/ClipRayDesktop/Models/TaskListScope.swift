// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import ClipRayCore

struct TaskListScope: Equatable {
  static func visibleSelection(_ current: UUID?, in ids: [UUID]) -> UUID? {
    if let current, ids.contains(current) { return current }
    return ids.first
  }

  var category: TaskCategory
  var destinationID: UUID?

  func afterRemovingLocation(_ id: UUID) -> Self {
    destinationID == id ? Self(category: .all, destinationID: nil) : self
  }

  func afterAddingTask() -> Self {
    destinationID == nil ? Self(category: .all, destinationID: nil) : self
  }

  func showsDestinationHighlight(for destinationID: UUID, selectedTaskID: UUID?) -> Bool {
    self.destinationID == destinationID && selectedTaskID == nil
  }
}
