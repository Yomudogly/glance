import Foundation

// Wire-only types keep attendees, unfiltered strings and conference details out of persistent records.
struct ListEntry: Decodable {
  let id: String
  let summary, summaryOverride, accessRole, timeZone, colorId, backgroundColor: String?
  let primary, deleted: Bool?

  func calendar() throws -> GoogleCalendar? {
    guard deleted != true else { return nil }
    guard !id.isEmpty, let role = accessRole, !role.isEmpty else { throw GoogleAPIError.badPayload }
    let name =
      [summaryOverride, summary].compactMap { $0 }.first { !$0.isEmpty } ?? "Untitled calendar"
    return GoogleCalendar(
      id: id, label: String(name.prefix(200)), role: role, primary: primary == true,
      timeZone: timeZone, backgroundColor: backgroundColor, colorID: colorId)
  }
}

struct PaletteResponse: Decodable {
  struct Color: Decodable { let background: String }
  let event, calendar: [String: Color]

  var palette: GooglePalette {
    GooglePalette(event: event.mapValues(\.background), calendar: calendar.mapValues(\.background))
  }
}

struct EventEntry: Decodable {
  struct Attendee: Decodable {
    let `self`: Bool?
    let responseStatus: String?
  }
  struct Conference: Decodable {
    struct Point: Decodable {
      let entryPointType, uri: String?
    }
    let entryPoints: [Point]?
  }

  let id: String
  let start, end, originalStartTime: EventTime?
  let summary, status, visibility, location, eventType, htmlLink, colorId, hangoutLink,
    recurringEventId, etag: String?
  let attendees: [Attendee]?
  let conferenceData: Conference?

  func event() throws -> GoogleEvent? {
    guard status != "cancelled", eventType != "workingLocation" else { return nil }
    guard !id.isEmpty, let from = try start?.value(), let to = try end?.value()
    else { throw GoogleAPIError.badPayload }
    switch (from, to) {
    case (.timed(let a, _), .timed(let b, _)) where a < b: break
    case (.day(let a), .day(let b)) where a < b: break
    default: throw GoogleAPIError.badPayload
    }

    let video =
      conferenceData?.entryPoints?.filter { $0.entryPointType == "video" }.compactMap(\.uri) ?? []
    let meeting = GoogleLinks.conference(video: video, hangout: hangoutLink, location: location)
    return GoogleEvent(
      id: id, start: from, end: to, summary: GoogleLinks.summary(summary),
      status: status ?? "confirmed", eventType: eventType ?? "default",
      visibility: visibility ?? "default",
      response: attendees?.first { $0.`self` == true }?.responseStatus,
      location: GoogleLinks.location(location),
      colorID: colorId, eventURL: GoogleLinks.event(htmlLink), meetingURL: meeting,
      recurringEventID: recurringEventId, originalStart: try originalStartTime?.value(),
      revision: etag)
  }
}

struct EventTime: Decodable {
  let date, dateTime, timeZone: String?

  func value() throws -> GoogleTime {
    if let date, dateTime == nil, Self.validDay(date) {
      return .day(date)
    }
    guard date == nil, let dateTime,
      let match = dateTime.wholeMatch(
        of:
          #/([0-9]{4}-[0-9]{2}-[0-9]{2})[Tt]([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]{1,9})?([Zz]|[+-][0-9]{2}:[0-9]{2})?/#
      ),
      Self.validDay(String(match.1)),
      let hour = Int(match.2), hour < 24, let minute = Int(match.3), minute < 60,
      let second = Int(match.4), second < 60
    else { throw GoogleAPIError.badPayload }

    let zone: TimeZone
    if let offset = match.6 {
      if offset.uppercased() == "Z" {
        zone = .gmt
      } else {
        guard let h = Int(offset.dropFirst().prefix(2)), h < 24,
          let m = Int(offset.suffix(2)), m < 60,
          let fixed = TimeZone(secondsFromGMT: (offset.first == "-" ? -1 : 1) * (h * 3600 + m * 60))
        else { throw GoogleAPIError.badPayload }
        zone = fixed
      }
    } else {
      guard let id = timeZone, let local = TimeZone(identifier: id) else {
        throw GoogleAPIError.badPayload
      }
      zone = local
    }

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = match.1.split(separator: "-").compactMap { Int($0) }
    let components = DateComponents(
      year: parts[0], month: parts[1], day: parts[2], hour: hour, minute: minute, second: second)
    guard let instant = calendar.date(from: components),
      calendar.date(instant, matchesComponents: components)
    else { throw GoogleAPIError.badPayload }
    // A repeated local hour has two possible instants. Never guess without an explicit offset.
    if match.6 == nil {
      let last = calendar.date(
        bySettingHour: hour, minute: minute, second: second, of: instant,
        matchingPolicy: .strict, repeatedTimePolicy: .last)
      guard last == instant else { throw GoogleAPIError.badPayload }
    }
    let fraction = match.5.flatMap { Double("0" + $0) } ?? 0
    return .timed(instant.addingTimeInterval(fraction), zone: timeZone)
  }

  private static func validDay(_ day: String) -> Bool {
    guard let match = day.wholeMatch(of: #/([0-9]{4})-([0-9]{2})-([0-9]{2})/#),
      let year = Int(match.1), year > 0, let month = Int(match.2), (1...12).contains(month),
      let day = Int(match.3)
    else { return false }
    let leap = year.isMultiple(of: 400) || (year.isMultiple(of: 4) && !year.isMultiple(of: 100))
    let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    return (1...lengths[month - 1]).contains(day)
  }
}
