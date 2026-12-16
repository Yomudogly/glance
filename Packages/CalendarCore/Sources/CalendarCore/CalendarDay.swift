import Foundation

/// A Gregorian local date. A route never accepts a timestamp, URL or arbitrary string.
public struct CalendarDay: RawRepresentable, Codable, Hashable, Sendable {
  public let rawValue: String

  public init?(rawValue: String) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    guard calendar.localDay(rawValue) != nil else { return nil }
    self.rawValue = rawValue
  }

  public init(_ date: Date, calendar: Calendar = .current) {
    let parts = calendar.civil.dateComponents([.year, .month, .day], from: date)
    rawValue = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
  }

  public func date(in calendar: Calendar = .current) -> Date? {
    calendar.civil.localDay(rawValue)
  }

  public init(from decoder: Decoder) throws {
    let data = try decoder.singleValueContainer()
    guard let value = Self(rawValue: try data.decode(String.self)) else {
      throw DecodingError.dataCorruptedError(in: data, debugDescription: "Invalid calendar day")
    }
    self = value
  }

  public func encode(to encoder: Encoder) throws {
    var data = encoder.singleValueContainer()
    try data.encode(rawValue)
  }
}

/// The medium grid remembers its selection until the local day changes.
public struct DaySelection: Codable, Equatable, Sendable {
  private var day: CalendarDay?
  private var pickedOn: CalendarDay?

  public init() {}

  public func selected(at now: Date, calendar: Calendar = .current) -> CalendarDay? {
    pickedOn == CalendarDay(now, calendar: calendar) ? day : nil
  }

  @discardableResult
  public mutating func press(
    _ target: CalendarDay?, at now: Date, calendar: Calendar = .current
  ) -> Route? {
    let today = CalendarDay(now, calendar: calendar)
    if let target, target == (selected(at: now, calendar: calendar) ?? today) {
      return .day(target)
    }
    guard let target, target != today else {
      self = Self()
      return nil
    }
    day = target
    pickedOn = today
    return nil
  }
}
