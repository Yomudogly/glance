import Foundation

extension Snapshot {
  /// Fictitious, isolated schedule for onboarding and gallery previews.
  public static func demo(at date: Date, calendar: Calendar = .current) -> Snapshot {
    let civil = calendar.civil
    let today = civil.startOfDay(for: date)
    guard let coverage = civil.agendaCoverage(at: date),
      let tomorrow = civil.date(byAdding: .day, value: 1, to: today)
    else {
      return Snapshot(produced: date, zone: civil.timeZone.identifier, demo: true, state: .refresh)
    }
    let first = Date(timeIntervalSince1970: (floor(date.timeIntervalSince1970 / 300) + 1) * 300)
    func dayString(_ date: Date) -> String {
      date.formatted(
        .verbatim(
          "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits)",
          locale: Locale(identifier: "en_US_POSIX"), timeZone: civil.timeZone, calendar: civil))
    }

    func appointment(
      _ title: String, at start: Date, minutes: Int, color: String,
      location: String? = nil, meeting: Bool = false
    ) -> ScheduleRow {
      ScheduleRow(
        id: UUID(), eventID: UUID(), joinID: meeting ? UUID() : nil,
        title: title, location: location, color: color,
        interval: .timed(start, start.addingTimeInterval(TimeInterval(minutes * 60))))
    }

    var rows = [
      ScheduleRow(
        id: UUID(), eventID: UUID(), title: "Studio day", color: "#F2994A",
        interval: .allDay(dayString(today), dayString(tomorrow))),
      appointment("Design review", at: first, minutes: 30, color: "#4285F4", meeting: true),
      appointment(
        "Project check-in", at: first.addingTimeInterval(3600), minutes: 30, color: "#0F9D81"),
      appointment("Focus time", at: first.addingTimeInterval(7200), minutes: 60, color: "#9367D8"),
      appointment(
        "Coffee with Alex", at: first.addingTimeInterval(11700), minutes: 45,
        color: "#D86176", location: "Garden Café"),
    ]
    if let morning = civil.date(bySettingHour: 9, minute: 30, second: 0, of: tomorrow) {
      rows.append(appointment("Team planning", at: morning, minutes: 45, color: "#4285F4"))
      rows.append(
        appointment("Workshop", at: morning.addingTimeInterval(5400), minutes: 60, color: "#0F9D81")
      )
    }

    return Snapshot(
      produced: date, zone: civil.timeZone.identifier, demo: true, state: .ready,
      sources: [
        ScheduleSource(success: date, coverage: coverage, rows: rows)
      ])
  }
}
