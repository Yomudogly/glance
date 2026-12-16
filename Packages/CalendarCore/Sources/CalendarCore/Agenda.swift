import Foundation

public struct Agenda: Codable, Equatable, Sendable {
  public var state: ScheduleState
  public var partial: Bool
  public var stale: Bool
  public var updated: Date?
  public var today: [Item]
  public var tomorrow: [Item]
  public var items: [Item] { today + tomorrow }

  public init(
    state: ScheduleState, partial: Bool = false, stale: Bool = false, updated: Date? = nil,
    today: [Item] = [], tomorrow: [Item] = []
  ) {
    self.state = state
    self.partial = partial
    self.stale = stale
    self.updated = updated
    self.today = today
    self.tomorrow = tomorrow
  }
}

public struct Item: Identifiable, Codable, Equatable, Sendable {
  public var id: UUID
  public var row: ScheduleRow
  public var start: Date
  public var end: Date
  public var ongoing: Bool
  public var tomorrow: Bool
  public var continuing: Bool
  public var allDay: Bool
  public var canJoin: Bool { row.joinID != nil }

  public init(
    id: UUID, row: ScheduleRow, start: Date, end: Date, ongoing: Bool,
    tomorrow: Bool, continuing: Bool, allDay: Bool
  ) {
    self.id = id
    self.row = row
    self.start = start
    self.end = end
    self.ongoing = ongoing
    self.tomorrow = tomorrow
    self.continuing = continuing
    self.allDay = allDay
  }

  fileprivate static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
    if lhs.allDay != rhs.allDay { return lhs.allDay }
    if lhs.ongoing != rhs.ongoing { return lhs.ongoing }
    if !lhs.ongoing, lhs.start != rhs.start { return lhs.start < rhs.start }
    if lhs.end != rhs.end { return lhs.end < rhs.end }
    return lhs.row.id < rhs.row.id
  }
}

extension Snapshot {
  /// The same projection drives both WidgetKit and the live menu.
  public func agenda(at now: Date, calendar: Calendar = .current) -> Agenda {
    project(on: nil, at: now, calendar: calendar)
  }

  /// The first group contains the entire selected civil day, including past events.
  /// The device clock still controls freshness and eligibility for live actions.
  public func agenda(on day: Date, at now: Date, calendar: Calendar = .current) -> Agenda {
    project(on: day, at: now, calendar: calendar)
  }

  private func project(on selected: Date?, at now: Date, calendar: Calendar) -> Agenda {
    let civil = calendar.civil
    guard schema == 1, let day = civil.dateInterval(of: .day, for: selected ?? now)
    else { return Agenda(state: .refresh) }
    let limit: Date
    if selected == nil {
      guard let next = civil.dateInterval(of: .day, for: day.end) else {
        return Agenda(state: .refresh)
      }
      limit = next.end
    } else {
      limit = day.end
    }
    let lowerBound = selected == nil ? now : day.start
    let liveDay = day.start <= now && now < day.end

    var agenda = Agenda(state: state, partial: partial, updated: oldestSuccess)
    if state == .loading && now >= loadingDeadline { agenda.state = .retry }
    guard state == .ready else { return agenda }

    var covered = false
    for source in sources {
      let from = max(lowerBound, source.coverage.start)
      let until = min(limit, source.coverage.end)
      guard !source.expired(at: now), from < until else {
        agenda.partial = true
        continue
      }
      covered = true
      let stale = source.stale(at: now)
      if stale { agenda.stale = true }
      if source.failed || source.coverage.start > day.start || source.coverage.end < limit {
        agenda.partial = true
      }
      for var row in source.rows {
        guard let (start, end, allDay) = row.interval.dates(in: civil) else {
          agenda.partial = true
          continue
        }
        guard end > from, start < until else { continue }
        let live = liveDay && !allDay && now < end
        if !live || stale || row.declined || now < start.addingTimeInterval(-600) {
          row.joinID = nil
        }
        var item = Item(
          id: row.id, row: row, start: start, end: end, ongoing: live && start <= now,
          tomorrow: start >= day.end, continuing: start < day.start || (!allDay && end > day.end),
          allDay: allDay
        )
        if item.tomorrow {
          item.continuing = !allDay && end > limit
          agenda.tomorrow.append(item)
        } else {
          agenda.today.append(item)
          // Long timed meetings stay in one group. All-day rows repeat per civil day.
          if allDay, end > day.end, until > day.end {
            item.id = row.continuationID
            item.tomorrow = true
            item.continuing = true
            agenda.tomorrow.append(item)
          }
        }
      }
    }

    if !covered {
      agenda.state = .refresh
    } else if agenda.today.isEmpty, agenda.tomorrow.isEmpty, agenda.stale || agenda.partial {
      agenda.state = .retry
    }
    agenda.today.sort(by: Item.precedes)
    agenda.tomorrow.sort(by: Item.precedes)
    return agenda
  }

  private var loadingDeadline: Date { produced.addingTimeInterval(3 * 60) }

  public func timeline(from now: Date, calendar: Calendar = .current) -> [Date] {
    let horizon = now.addingTimeInterval(24 * 3600)
    let civil = calendar.civil
    var deadlines = Set<Date>()
    var meetings = Set<Date>()
    var joins = Set<Date>()
    if state == .loading { deadlines.insert(loadingDeadline) }
    var day = now
    while let midnight = civil.dateInterval(of: .day, for: day)?.end, midnight > day,
      midnight <= horizon
    {
      deadlines.insert(midnight)
      day = midnight
    }
    for source in sources where !source.expired(at: now) {
      deadlines.insert(source.expiry)
      deadlines.insert(source.staleDate)
      for row in source.rows {
        guard case .timed(let start, let end) = row.interval, end > now else { continue }
        if row.joinID != nil, !row.declined, !source.failed {
          let enable = start.addingTimeInterval(-600)
          if enable < min(source.staleDate, source.expiry) { joins.insert(enable) }
        }
        if start < source.expiry { meetings.insert(start) }
        if end < source.expiry { meetings.insert(end) }
      }
    }

    // Work backwards so a dense cluster ends with an up-to-date entry. A hard
    // deadline must not disappear behind a nearby meeting or Join transition.
    var transitions = [Date]()
    for group in [deadlines, meetings, joins] {
      for date in group.sorted(by: >) where now < date && date <= horizon {
        if !transitions.contains(where: { abs(date.timeIntervalSince($0)) < 300 }) {
          transitions.append(date)
        }
      }
    }
    // A change just after a higher-priority boundary still needs an entry,
    // otherwise the agenda could stay on "next" for an entire meeting.
    let pending = meetings.union(joins).filter { $0 > now && $0 <= horizon }.sorted()
    var next = 0
    var result = [now]
    for entry in transitions.sorted() {
      result.append(entry)
      while next < pending.count, pending[next] <= entry { next += 1 }
      if next < pending.count, pending[next].timeIntervalSince(entry) < 300 {
        let catchUp = min(entry.addingTimeInterval(300), horizon)
        if !transitions.contains(where: { abs($0.timeIntervalSince(catchUp)) < 300 }) {
          result.append(catchUp)
        }
      }
    }
    return result
  }
}

extension Calendar {
  /// Both transports and the demo cover leading and trailing dates for every weekday order.
  package func agendaCoverage(at date: Date) -> DateInterval? {
    let local = civil
    guard let month = local.dateInterval(of: .month, for: date),
      let start = local.date(byAdding: .day, value: -7, to: month.start),
      let end = local.date(byAdding: .day, value: 8, to: month.end)
    else { return nil }
    return DateInterval(start: local.startOfDay(for: start), end: local.startOfDay(for: end))
  }
}
