import Foundation
import Testing

@testable import CalendarCore

struct DayAgendaTests {
  private let ny: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
  }()
  private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
  private var now: Date { date("2026-05-15T12:00:00-04:00") }

  private func meeting(_ title: String, _ start: String, _ end: String) -> ScheduleRow {
    ScheduleRow(
      id: UUID(), eventID: UUID(), joinID: UUID(), title: title,
      interval: .timed(date(start), date(end)))
  }

  private func snapshot(_ rows: [ScheduleRow], at time: Date? = nil) -> Snapshot {
    var input = Snapshot.demo(at: time ?? now, calendar: ny)
    input.sources[0].rows = rows
    return input
  }

  @Test func selectedDayKeepsHistoryWithoutChangingLiveDefaults() {
    let past = meeting("Past", "2026-05-15T09:00:00-04:00", "2026-05-15T12:00:00-04:00")
    let current = meeting("Now", "2026-05-15T12:00:00-04:00", "2026-05-15T13:00:00-04:00")
    let upcoming = meeting("Next", "2026-05-15T12:10:00-04:00", "2026-05-15T13:10:00-04:00")
    let tomorrow = meeting("Later", "2026-05-16T00:00:00-04:00", "2026-05-16T01:00:00-04:00")
    let input = snapshot([tomorrow, upcoming, past, current])
    let result = input.agenda(on: now, at: now, calendar: ny)
    #expect(result.today.map(\.id) == [current.id, past.id, upcoming.id])
    #expect(result.tomorrow.isEmpty)
    #expect(result.items.filter(\.canJoin).map(\.id) == [current.id, upcoming.id])
    #expect(result.items.filter(\.ongoing).map(\.id) == [current.id])
    #expect(
      input.agenda(at: now, calendar: ny).items.map(\.id) == [current.id, upcoming.id, tomorrow.id])
  }

  @Test func historicalAndFutureDatesDoNotBorrowLiveActions() {
    let event = meeting("Long", "2026-05-11T08:00:00-04:00", "2026-05-20T15:00:00-04:00")
    let input = snapshot([event])
    for selected in [date("2026-05-11T11:00:00-04:00"), date("2026-05-20T12:00:00-04:00")] {
      let result = input.agenda(on: selected, at: now, calendar: ny)
      #expect(result.today.map(\.id) == [event.id])
      #expect(result.today.first?.continuing == true)
      #expect(result.items.allSatisfy { !$0.canJoin && !$0.ongoing && !$0.tomorrow })
      #expect(result.items.first?.row.eventID == event.eventID)
    }
    #expect(input.agenda(on: now, at: now, calendar: ny).items.first?.canJoin == true)
  }

  @Test func dateOnlyTasksAndOverlappingRowsUseHalfOpenIntervals() {
    let day = date("2026-05-28T18:00:00-04:00")
    let trip = ScheduleRow(id: UUID(), title: "Trip", interval: .allDay("2026-05-27", "2026-05-29"))
    let task = ScheduleRow(
      id: UUID(), title: "Pack", interval: .allDay("2026-05-28", "2026-05-29"), isTask: true)
    let overnight = meeting("Night", "2026-05-27T23:00:00-04:00", "2026-05-28T01:00:00-04:00")
    let endsAtStart = meeting("Previous", "2026-05-27T22:00:00-04:00", "2026-05-28T00:00:00-04:00")
    let startsAtEnd = meeting("Next", "2026-05-29T00:00:00-04:00", "2026-05-29T01:00:00-04:00")
    let input = snapshot([trip, task, startsAtEnd, overnight, endsAtStart])
    let result = input.agenda(on: day, at: now, calendar: ny)
    #expect(result.state == .ready && !result.partial && !result.stale)
    #expect(result.today.map(\.id) == [trip.id, task.id, overnight.id])
    #expect(result.today.filter(\.continuing).map(\.id) == [trip.id, overnight.id])
    #expect(result.tomorrow.isEmpty)
    #expect(
      input.agenda(on: date("2026-05-29T03:00:00-04:00"), at: now, calendar: ny).items.map(\.id)
        == [startsAtEnd.id])
  }

  @Test func coverageAndAgeAreCheckedSeparately() {
    let day = date("2026-05-30T12:30:00-04:00")
    let empty = snapshot([])
    #expect(empty.agenda(on: day, at: now, calendar: ny).state == .ready)
    #expect(empty.agenda(on: day, at: now.addingTimeInterval(1800), calendar: ny).state == .retry)
    #expect(
      empty.agenda(on: day, at: now.addingTimeInterval(86400), calendar: ny).state == .refresh)
    var short = empty
    short.sources[0].coverage.end = date("2026-05-23T00:00:00-04:00")
    let missing = short.agenda(on: day, at: now, calendar: ny)
    #expect(missing.state == .refresh && missing.partial)
    let later = meeting("Later", "2026-05-30T10:00:00-04:00", "2026-05-30T11:00:00-04:00")
    short.sources.append(contentsOf: snapshot([later]).sources)
    let partial = short.agenda(on: day, at: now, calendar: ny)
    #expect(partial.state == .ready && partial.partial)
    #expect(partial.items.map(\.id) == [later.id])
    short.sources[1].coverage.end = date("2026-05-30T09:00:00-04:00")
    let incomplete = short.agenda(on: day, at: now, calendar: ny)
    #expect(incomplete.state == .retry && incomplete.items.isEmpty)
  }

  @Test func failedSourceNeverOffersJoinOrClaimsCompleteness() {
    let meeting = meeting("Now", "2026-05-15T12:00:00-04:00", "2026-05-15T13:00:00-04:00")
    var input = snapshot([meeting])
    input.sources[0].failed = true
    let stale = input.agenda(on: now, at: now, calendar: ny)
    #expect(stale.partial && stale.stale)
    #expect(stale.today.first?.canJoin == false)
    #expect(
      input.agenda(on: date("2026-05-01T12:00:00-04:00"), at: now, calendar: ny).state == .retry)
    input.state = .loading
    #expect(input.agenda(on: now, at: now.addingTimeInterval(180), calendar: ny).state == .retry)
  }

  @Test func daylightSavingDaysIncludeTheirLastMinute() throws {
    for (start, end, hours) in [("2026-03-08", "2026-03-09", 23), ("2026-11-01", "2026-11-02", 25)]
    {
      let first = try #require(ny.localDay(start))
      let next = try #require(ny.localDay(end))
      let task = ScheduleRow(
        id: UUID(), title: "Check clock", interval: .allDay(start, end), isTask: true)
      let late = ScheduleRow(
        id: UUID(), title: "Late", interval: .timed(next.addingTimeInterval(-60), next))
      let input = snapshot([task, late], at: first.addingTimeInterval(-600))
      let result = input.agenda(on: first, at: input.produced, calendar: ny)
      #expect(result.items.map(\.id) == [task.id, late.id])
      let item = try #require(result.items.first)
      #expect(item.end.timeIntervalSince(item.start) == Double(hours * 3600))
    }
  }
}
