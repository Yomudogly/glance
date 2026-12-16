import CalendarCore
import Foundation

/// A missing feed is the normal state for an existing Calendar-only installation.
struct TaskFeed: Codable, Sendable, Equatable {
  struct ListWindow: Codable, Sendable, Equatable {
    var success: Date
    var coverage: DateInterval
    var rows: [String: ScheduleRow]
    var failed = false

    var health: ScheduleSource {
      ScheduleSource(success: success, coverage: coverage, failed: failed, rows: [])
    }

    var source: ScheduleSource {
      ScheduleSource(
        success: success, coverage: coverage, failed: failed,
        rows: rows.keys.sorted().compactMap { rows[$0] })
    }
  }

  var lists: [String: ListWindow] = [:]
  // A complete, empty list is fresh coverage too. A nil value means no such fetch.
  var emptyCoverage: ScheduleSource?
  var problem: String?
  var needsConsent = false
  var cooldown: Date?

  mutating func replace(_ listID: String, tasks: [GoogleTask], window: FetchWindow, at time: Date)
    throws
  {
    let old = lists[listID]?.rows
    var rows: [String: ScheduleRow] = [:]
    for task in tasks {
      guard let interval = Interval.taskDay(task.day) else { throw GoogleAPIError.badPayload }
      let label = GoogleLinks.summary(task.title)
      rows[task.id] = ScheduleRow(
        id: old?[task.id]?.interval == interval ? old?[task.id]?.id ?? UUID() : UUID(),
        title: label ?? "Task",
        color: "#4285F4", interval: interval, isTask: true)
    }
    lists[listID] = ListWindow(success: time, coverage: window.range, rows: rows)
  }

  mutating func retireActions() {
    for list in lists.keys {
      guard var window = lists[list] else { continue }
      for id in window.rows.keys { window.rows[id]?.id = UUID() }
      lists[list] = window
    }
  }

  mutating func clear() {
    lists.removeAll()
    emptyCoverage = nil
  }

  mutating func markFailed() {
    emptyCoverage?.failed = true
    for id in lists.keys { lists[id]?.failed = true }
  }

  /// Failure on the optional Tasks endpoint never invalidates a working Calendar grant.
  /// Return false for an isolated list error so remaining lists can still sync.
  mutating func record(_ error: Error, listID: String? = nil) -> Bool {
    switch error as? GoogleAPIError {
    case .forbidden where listID != nil:
      if let listID { lists[listID] = nil }
      problem = "A task list is no longer available."
      return false
    case .unauthorized, .missingScope, .restricted, .forbidden:
      clear()
      needsConsent = true
      problem = "Google Tasks access is unavailable. Connect Tasks again to resume."
    case .disabled:
      clear()
      problem = "Enable the Google Tasks API in your project, then refresh."
    case .quota(let until), .transient(let until):
      cooldown = until
      problem = "Google Tasks is temporarily unavailable. Glance will retry."
    default:
      problem = "Couldn’t refresh Google Tasks. Try again later."
      if let listID {
        lists[listID]?.failed = true
        return false
      }
    }
    markFailed()
    return true
  }
}
