import CalendarCore
import Foundation

public struct Destination: Equatable, Sendable {
  public static let calendar = URL(string: "https://calendar.google.com/calendar/")!
  public static let draft = URL(
    string: "https://calendar.google.com/calendar/r/eventedit?action=TEMPLATE")!
  static func day(_ day: CalendarDay) -> Destination {
    let path = day.rawValue.split(separator: "-").compactMap { Int($0) }.map(String.init).joined(
      separator: "/")
    return Destination(calendar.appending(path: "r/day/" + path))
  }

  public let url: URL
  public let explanation: String?

  init(_ url: URL, _ explanation: String? = nil) {
    self.url = url
    self.explanation = explanation
  }
}

struct Projection {
  var snapshot: Snapshot
  var labels: [UUID: String] = [:]
}

extension Library {
  func project(at date: Date, fixture: Snapshot?, syncing: Bool) -> Projection {
    let prefs = preferences
    if demo, accounts.isEmpty, var sample = fixture {
      sample.clock = prefs.clock
      for i in sample.sources.indices {
        sample.sources[i].rows = sample.sources[i].rows.compactMap { row in
          if case .allDay = row.interval, !prefs.showAllDay { return nil }
          if prefs.privacy { return ScheduleRow(id: row.id, title: "Busy", interval: row.interval) }
          var copy = row
          if !prefs.showLocation { copy.location = nil }
          return copy
        }
      }
      return Projection(snapshot: sample)
    }
    let active = accounts.filter { !$0.pendingRemoval }
    var result = Projection(
      snapshot: Snapshot(
        produced: date, zone: TimeZone.current.identifier,
        clock: prefs.clock, state: .ready))
    var missing = false
    let labels = active.flatMap { account in
      account.calendars.filter { account.selected.contains($0.id) }.map(\.label)
    }
    let counts = Dictionary(grouping: labels, by: { $0 }).mapValues(\.count)
    var ordinals = [String: Int]()
    for account in active {
      if account.problem != nil { missing = true }
      guard !account.reconnect else {
        missing = true
        continue
      }
      if let feed = account.taskFeed {
        if feed.problem != nil { missing = true }
        if feed.lists.isEmpty {
          if let coverage = feed.emptyCoverage, !coverage.expired(at: date) {
            result.snapshot.sources.append(coverage)
          } else {
            missing = true
          }
        }
        for key in feed.lists.keys.sorted() {
          guard var source = feed.lists[key]?.source, !source.expired(at: date) else {
            missing = true
            continue
          }
          if prefs.privacy {
            source.rows = source.rows.map {
              ScheduleRow(id: $0.id, title: "Busy", interval: $0.interval)
            }
          }
          result.snapshot.sources.append(source)
        }
      }
      for calendar in account.calendars
      where calendar.readable && account.selected.contains(calendar.id) {
        guard let window = account.windows[calendar.id], !window.emptySource.expired(at: date)
        else {
          missing = true
          continue
        }
        var label = calendar.label
        if (counts[label] ?? 0) > 1 {
          ordinals[label, default: 0] += 1
          label += " · \(ordinals[label, default: 0])"
        }
        var source = window.emptySource
        for key in window.entries.keys.sorted() {
          guard let entry = window.entries[key],
            let row = entry.row(
              prefs, color: account.palette.color(for: entry.event, calendar: calendar))
          else { continue }
          source.rows.append(row)
          if row.color != nil { result.labels[row.id] = label }
        }
        result.snapshot.sources.append(source)
      }
    }
    if result.snapshot.sources.isEmpty {
      if active.isEmpty {
        result.snapshot.state = .connect
      } else if active.allSatisfy(\.reconnect) {
        result.snapshot.state = .reconnect
      } else if active.allSatisfy({ $0.didSelectPrimary && $0.selected.isEmpty }) && !missing {
        result.snapshot.state = .choose
      } else if syncing {
        result.snapshot.state = .loading
      } else {
        result.snapshot.state = missing ? .retry : .refresh
      }
    } else {
      result.snapshot.partial = missing
    }
    return result
  }

  /// Re-evaluate the current private record at click time, including stale rendered buttons.
  func resolve(_ route: Route, now: Date) -> Destination? {
    let unavailable = Destination(
      Destination.calendar, "This shortcut is no longer available. Check Calendar.")
    let key: UUID
    let joining: Bool
    switch route {
    case .calendar: return Destination(Destination.calendar)
    case .day(let day): return .day(day)
    case .task(let id):
      guard !preferences.privacy, !demo else { return unavailable }
      for account in accounts where !account.pendingRemoval && !account.reconnect {
        guard let feed = account.taskFeed, !feed.needsConsent else { continue }
        for window in feed.lists.values where !window.health.expired(at: now) {
          guard let row = window.rows.values.first(where: { $0.id == id && $0.isTask }),
            case .allDay(let start, _) = row.interval,
            let day = CalendarDay(rawValue: start)
          else { continue }
          return .day(day)
        }
      }
      return unavailable
    case .new: return Destination(Destination.draft)
    case .accounts, .calendars, .refresh: return nil
    case .join(let id): (key, joining) = (id, true)
    case .event(let id): (key, joining) = (id, false)
    }
    if demo {
      return Destination(Destination.calendar, "Demo events have no live meetings or event pages.")
    }
    guard !preferences.privacy else { return unavailable }
    for account in accounts where !account.reconnect && !account.pendingRemoval {
      for calendar in account.calendars
      where calendar.readable && account.selected.contains(calendar.id) {
        guard let window = account.windows[calendar.id], !window.emptySource.expired(at: now) else {
          continue
        }
        for entry in window.entries.values {
          guard
            joining
              ? (entry.joinKey == key || entry.previousJoins.contains(key)) : entry.eventKey == key,
            let row = entry.row(preferences, color: ""), row.color != nil
          else { continue }
          if !joining { return entry.eventURL.map { Destination($0) } ?? unavailable }
          if row.joinID == key, !window.emptySource.stale(at: now),
            case .timed(let start, let end) = row.interval, now >= start.addingTimeInterval(-600),
            now < end,
            let room = GoogleLinks.meeting(entry.event.meetingURL?.absoluteString)
          {
            return Destination(room)
          }
          return Destination(
            entry.eventURL ?? Destination.calendar,
            "Meeting unavailable. Review the event in Calendar.")
        }
      }
    }
    return unavailable
  }
}
