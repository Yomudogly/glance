import Foundation

public enum ClockStyle: String, CaseIterable, Codable, Sendable {
  case system, twelve, twentyFour

  public func format(_ date: Date) -> String {
    format(date, timeZone: .current, locale: .current)
  }

  public func format(_ date: Date, timeZone: TimeZone, locale: Locale) -> String {
    switch self {
    case .system:
      date.formatted(
        Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone))
    case .twelve:
      date.formatted(
        .verbatim(
          "\(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)):\(minute: .twoDigits) \(dayPeriod: .standard(.abbreviated))",
          locale: locale, timeZone: timeZone, calendar: .current))
    case .twentyFour:
      date.formatted(
        .verbatim(
          "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
          locale: locale, timeZone: timeZone, calendar: .current))
    }
  }
}

public enum ScheduleState: String, Codable, Sendable {
  case ready, connect, choose, loading, retry, reconnect, refresh
}

public struct Snapshot: Codable, Equatable, Sendable {
  public var schema = 1
  public var generation: UUID
  public var produced: Date
  public var zone: String
  public var clock: ClockStyle
  public var demo: Bool
  public var state: ScheduleState
  public var partial: Bool
  public var sources: [ScheduleSource]

  public init(
    generation: UUID = UUID(), produced: Date, zone: String, clock: ClockStyle = .system,
    demo: Bool = false, state: ScheduleState, partial: Bool = false, sources: [ScheduleSource] = []
  ) {
    self.generation = generation
    self.produced = produced
    self.zone = zone
    self.clock = clock
    self.demo = demo
    self.state = state
    self.partial = partial
    self.sources = sources
  }

  public var oldestSuccess: Date? { sources.map(\.success).min() }
  public var expires: Date? { sources.map(\.expiry).min() }

  public func validate() -> Bool {
    guard schema == 1, produced.isRepresentable, zone.utf8.count <= 128,
      let timeZone = TimeZone(identifier: zone), sources.count <= 1024
    else { return false }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    var ids = Set<UUID>()
    for source in sources {
      guard source.success.isRepresentable,
        source.coverage.start.isRepresentable, source.coverage.duration > 0,
        source.coverage.end.isRepresentable, source.rows.count <= 20_000 - ids.count
      else { return false }
      for row in source.rows {
        if row.isTask {
          guard case .allDay = row.interval, row.eventID == nil, row.joinID == nil else {
            return false
          }
        }
        guard ids.insert(row.id).inserted, !row.title.isEmpty,
          row.title.utf8.count <= 4096, (row.location?.utf8.count ?? 0) <= 4096,
          (row.color?.utf8.count ?? 0) <= 32,
          row.interval.dates(in: calendar) != nil
        else { return false }
      }
    }
    return true
  }
}

public struct ScheduleSource: Codable, Equatable, Sendable {
  public var success: Date
  public var coverage: DateInterval
  public var failed: Bool
  public var rows: [ScheduleRow]

  public init(success: Date, coverage: DateInterval, failed: Bool = false, rows: [ScheduleRow]) {
    self.success = success
    self.coverage = coverage
    self.failed = failed
    self.rows = rows
  }

  var staleDate: Date { success.addingTimeInterval(30 * 60) }
  public var expiry: Date { min(coverage.end, success.addingTimeInterval(24 * 3600)) }
  public func stale(at date: Date) -> Bool { failed || date >= staleDate }
  public func expired(at date: Date) -> Bool { date < coverage.start || date >= expiry }
}

/// Only presentation fields and opaque IDs can cross the app group boundary.
public struct ScheduleRow: Codable, Equatable, Sendable, Identifiable {
  public var id: UUID
  // Today's and tomorrow's copies of a multi-day row coexist in a single ForEach.
  // Reserve a separate display-only namespace by flipping a UUIDv4 version bit.
  var continuationID: UUID {
    var bytes = id.uuid
    bytes.6 ^= 0x80
    return UUID(uuid: bytes)
  }
  public var eventID: UUID?
  public var joinID: UUID?
  public var title: String
  public var location: String?
  public var color: String?
  public var interval: Interval
  public var declined: Bool
  public var tentative: Bool
  // Missing in snapshots from the Calendar-only release.
  private var task: Bool?
  public var isTask: Bool { task == true }

  public init(
    id: UUID, eventID: UUID? = nil, joinID: UUID? = nil, title: String,
    location: String? = nil, color: String? = nil, interval: Interval,
    declined: Bool = false, tentative: Bool = false, isTask: Bool = false
  ) {
    self.id = id
    self.eventID = eventID
    self.joinID = joinID
    self.title = title
    self.location = location
    self.color = color
    self.interval = interval
    self.declined = declined
    self.tentative = tentative
    self.task = isTask ? true : nil
  }
}

public enum Interval: Codable, Equatable, Sendable {
  case timed(Date, Date)
  case allDay(String, String)

  /// Keep the scheduled day literal regardless of where the Mac travels.
  public static func taskDay(_ day: String) -> Interval? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    guard let start = calendar.localDay(day),
      let end = calendar.date(byAdding: .day, value: 1, to: start)
    else { return nil }
    let next = end.formatted(
      .verbatim(
        "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: calendar))
    return next.utf8.count == 10 ? .allDay(day, next) : nil
  }

  func dates(in calendar: Calendar) -> (start: Date, end: Date, allDay: Bool)? {
    switch self {
    case .timed(let start, let end):
      guard start.isRepresentable, end.isRepresentable, start < end else { return nil }
      return (start, end, false)
    case .allDay(let start, let end):
      guard start < end, let first = calendar.localDay(start), let last = calendar.localDay(end),
        first < last
      else { return nil }
      return (first, last, true)
    }
  }
}

extension Date {
  fileprivate var isRepresentable: Bool {
    self > .distantPast && self < .distantFuture
  }
}

extension Calendar {
  // Day-only values refer to civil dates, regardless of the display locale's calendar.
  var civil: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar
  }

  func localDay(_ text: String) -> Date? {
    guard text.utf8.count == 10 else { return nil }
    let parts = text.split(separator: "-")
    guard parts.map(\.utf8.count) == [4, 2, 2],
      parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
      let year = Int(parts[0]), year > 0, let month = Int(parts[1]), let day = Int(parts[2])
    else { return nil }
    let components = DateComponents(year: year, month: month, day: day)
    guard let date = date(from: components),
      component(.year, from: date) == year, component(.month, from: date) == month,
      component(.day, from: date) == day
    else { return nil }
    return startOfDay(for: date)
  }
}
