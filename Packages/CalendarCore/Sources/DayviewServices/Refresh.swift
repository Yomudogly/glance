import CalendarCore
import Foundation

extension Account {
  mutating func markFailed() {
    taskFeed?.markFailed()
    for id in windows.keys { windows[id]?.failed = true }
  }

  /// Return true when further requests on this grant must stop for this cycle.
  mutating func record(_ error: Error, source: String? = nil) -> Bool {
    if let auth = error as? AuthError {
      problem = auth.localizedDescription
      reconnect = auth.requiresReconnect
    } else {
      switch error as? GoogleAPIError {
      case .unauthorized, .missingScope:
        reconnect = true
        problem = "Google access is incomplete. Reconnect and grant Calendar read access."
      case .restricted:
        reconnect = true
        problem = "Access blocked. Contact your Workspace administrator before reconnecting."
      case .disabled:
        problem = "Enable the Google Calendar API for this OAuth project, then refresh."
        windows = [:]
      case .forbidden:
        if let source {
          denied.insert(source)
          windows[source] = nil
          listed = nil
          problem = "A calendar is unavailable. Check sharing permissions."
          return false
        }
        windows = [:]
        problem = "Calendar list access denied. Check Google permissions."
      case .quota(let until):
        cooldown = until
        problem = "Google quota reached. Glance will wait before retrying."
      case .transient(let until):
        problem = "Google is temporarily unavailable. Glance will retry."
        if let source {
          sourceCooldowns[source] = until
          windows[source]?.failed = true
          return false
        }
        cooldown = until
      case .offline: problem = "Offline. Check your connection."
      default:
        problem = "Unexpected Calendar response. Refresh to try again."
        if let source {
          windows[source]?.failed = true
          return false
        }
      }
    }
    if reconnect {
      windows = [:]
      taskFeed?.clear()
    }
    if let source {
      windows[source]?.failed = true
    } else {
      markFailed()
    }
    return true
  }
}

struct FetchWindow: Sendable {
  let zone: TimeZone
  let range: DateInterval

  init(at date: Date, zone: TimeZone = .current) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    self.zone = zone
    range = calendar.agendaCoverage(at: date) ?? DateInterval(start: date, duration: 0)
  }
}
