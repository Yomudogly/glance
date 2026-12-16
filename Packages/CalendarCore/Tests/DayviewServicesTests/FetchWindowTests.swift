import CalendarCore
import Foundation
import Testing

@testable import DayviewServices

struct FetchWindowTests {
  @Test func fullGridCoverageUsesLocalMidnightsAcrossDstAndYearChanges() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let parser = ISO8601DateFormatter()
    for (instant, from, to) in [
      ("2026-03-31T23:59:59-04:00", "2026-02-22T00:00:00-05:00", "2026-04-09T00:00:00-04:00"),
      ("2026-11-01T00:00:00-04:00", "2026-10-25T00:00:00-04:00", "2026-12-09T00:00:00-05:00"),
      ("2026-12-31T23:59:59-05:00", "2026-11-24T00:00:00-05:00", "2027-01-09T00:00:00-05:00"),
      ("2024-02-29T12:00:00-05:00", "2024-01-25T00:00:00-05:00", "2024-03-09T00:00:00-05:00"),
    ] {
      let now = try #require(parser.date(from: instant))
      let window = FetchWindow(at: now, zone: calendar.timeZone)
      #expect(window.range.start == parser.date(from: from))
      #expect(window.range.end == parser.date(from: to))
      let demo = Snapshot.demo(at: now, calendar: calendar)
      #expect(demo.sources.first?.coverage == window.range)
      #expect(demo.agenda(on: window.range.start, at: now, calendar: calendar).state == .ready)
      #expect(demo.agenda(on: window.range.end, at: now, calendar: calendar).state == .refresh)
    }
  }
}
