import Foundation

public struct GoogleCalendar: Codable, Sendable, Equatable {
  public var id: String
  public var label: String
  public var role: String
  public var primary: Bool
  public var timeZone: String?
  public var backgroundColor: String?
  public var colorID: String?

  public var readable: Bool { ["owner", "writer", "reader"].contains(role) }

  public init(
    id: String, label: String, role: String, primary: Bool = false, timeZone: String? = nil,
    backgroundColor: String? = nil, colorID: String? = nil
  ) {
    self.id = id
    self.label = label
    self.role = role
    self.primary = primary
    self.timeZone = timeZone
    self.backgroundColor = backgroundColor
    self.colorID = colorID
  }
}

public struct GooglePalette: Codable, Sendable, Equatable {
  public var event: [String: String]
  public var calendar: [String: String]

  public init(event: [String: String] = [:], calendar: [String: String] = [:]) {
    self.event = event
    self.calendar = calendar
  }

  public func color(for event: GoogleEvent?, calendar: GoogleCalendar) -> String {
    let options = [
      event?.colorID.flatMap { self.event[$0] }, calendar.backgroundColor,
      calendar.colorID.flatMap { self.calendar[$0] },
    ]
    return options.compactMap { $0 }.first { $0.wholeMatch(of: #/#[a-fA-F0-9]{6}/#) != nil }
      ?? "#007AFF"
  }
}

public enum GoogleTime: Codable, Sendable, Equatable {
  case timed(Date, zone: String?)
  /// Gregorian YYYY-MM-DD, not a UTC instant. An end date is exclusive.
  case day(String)
}

/// Private app record. Never write this object directly to the App Group.
public struct GoogleEvent: Codable, Sendable, Equatable {
  public var id: String
  public var start: GoogleTime
  public var end: GoogleTime
  public var summary: String?
  public var status: String
  public var eventType: String
  public var visibility: String
  public var response: String?
  public var location: String?
  public var colorID: String?
  public var eventURL: URL?
  public var meetingURL: URL?
  public var recurringEventID: String?
  public var originalStart: GoogleTime?
  public var revision: String?

  public init(
    id: String, start: GoogleTime, end: GoogleTime, summary: String? = nil,
    status: String = "confirmed", eventType: String = "default", visibility: String = "default",
    response: String? = nil, location: String? = nil, colorID: String? = nil,
    eventURL: URL? = nil, meetingURL: URL? = nil, recurringEventID: String? = nil,
    originalStart: GoogleTime? = nil, revision: String? = nil
  ) {
    self.id = id
    self.start = start
    self.end = end
    self.summary = summary
    self.status = status
    self.eventType = eventType
    self.visibility = visibility
    self.response = response
    self.location = location
    self.colorID = colorID
    self.eventURL = eventURL
    self.meetingURL = meetingURL
    self.recurringEventID = recurringEventID
    self.originalStart = originalStart
    self.revision = revision
  }
}
