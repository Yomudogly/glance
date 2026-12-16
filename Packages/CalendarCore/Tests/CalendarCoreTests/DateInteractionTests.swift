import CalendarCore
import Foundation
import Testing

@testable import DayviewUI

struct DateInteractionTests {
  private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    calendar.firstWeekday = 2
    return calendar
  }

  @Test func dateURLsMustBeCanonical() throws {
    let date = try #require(CalendarDay(rawValue: "2028-02-29"))
    #expect(Route(Route.day(date).url) == .day(date))
    let task = Route.task(UUID())
    #expect(Route(task.url) == task)
    for raw in [
      "day/2026-02-29", "day/2026-13-01", "day/2026-1-01", "day/2026-01-01?",
      "day/2026-01-01#", "day/2026-01-01/", "day/%32026-01-01", "day/https://example.invalid",
      "task/other", "task/2026-01-01",
    ] {
      #expect(Route(try #require(URL(string: "dayview-local://" + raw))) == nil)
    }
  }

  @Test func activeDateOpensEvenAfterLongDelayAndResetClearsSelection() throws {
    let first = try #require(CalendarDay(rawValue: "2026-01-05"))
    let other = try #require(CalendarDay(rawValue: "2026-01-06"))
    let now = try #require(first.date(in: utc))
    var selection = DaySelection()
    func press(_ date: CalendarDay?, _ elapsed: TimeInterval) -> Route? {
      selection.press(
        date, at: now.addingTimeInterval(elapsed), calendar: utc)
    }
    #expect(press(first, 0) == .day(first))
    #expect(selection.selected(at: now, calendar: utc) == nil)
    #expect(press(other, 0.15) == nil)
    selection = try JSONDecoder().decode(DaySelection.self, from: JSONEncoder().encode(selection))
    #expect(press(other, 0.45) == .day(other))
    #expect(press(other, 0.5) == .day(other))
    #expect(press(other, 2) == .day(other))
    #expect(press(other, 3600) == .day(other))
    #expect(selection.selected(at: now.addingTimeInterval(3600), calendar: utc) == other)
    #expect(press(nil, 3601) == nil)
    #expect(selection.selected(at: now, calendar: utc) == nil)
    #expect(press(other, 3602) == nil)
    #expect(selection.selected(at: now.addingTimeInterval(86400), calendar: utc) == nil)
  }

  @Test func todayRestoresOverviewFirstThenOpensCalendar() throws {
    let today = try #require(CalendarDay(rawValue: "2026-12-15"))
    let tomorrow = try #require(CalendarDay(rawValue: "2026-12-16"))
    let now = try #require(today.date(in: utc))
    var selection = DaySelection()
    #expect(selection.press(tomorrow, at: now, calendar: utc) == nil)
    var back = selection
    #expect(back.press(nil, at: now, calendar: utc) == nil)
    #expect(selection.press(today, at: now, calendar: utc) == nil)
    #expect(selection == back)
    #expect(selection.press(today, at: now, calendar: utc) == .day(today))
    #expect(selection == DaySelection())
    #expect(selection.press(tomorrow, at: now, calendar: utc) == nil)
    let midnight = try #require(tomorrow.date(in: utc))
    #expect(
      selection.press(tomorrow, at: midnight, calendar: utc) == .day(tomorrow))
  }

  @Test func gridButtonsMapToCivilDatesAcrossYearsAndLeapDays() throws {
    let january = try #require(CalendarDay(rawValue: "2026-01-01")?.date(in: utc))
    let grid = MonthGrid(date: january, calendar: utc, rowHeight: 18)
    #expect(grid.day(at: 0)?.rawValue == "2025-12-29")
    #expect(grid.day(at: 3)?.rawValue == "2026-01-01")
    #expect(grid.day(at: 34)?.rawValue == "2026-02-01")
    #expect(grid.day(at: 35) == nil)
    let leap = try #require(CalendarDay(rawValue: "2028-02-01")?.date(in: utc))
    #expect(
      MonthGrid(date: leap, calendar: utc, rowHeight: 18).day(at: 29)?.rawValue == "2028-02-29")
  }

  @Test func selectedDatesRetainAllDayItemsAndSkipPastCountdown() throws {
    let now = try #require(CalendarDay(rawValue: "2026-01-05")?.date(in: utc)).addingTimeInterval(
      43200)
    var snapshot = Snapshot.demo(at: now, calendar: utc)
    snapshot.sources[0].rows = [
      ScheduleRow(
        id: UUID(), title: "Earlier", interval: .timed(now.addingTimeInterval(-1800), now)),
      ScheduleRow(
        id: UUID(), title: "Appointment",
        interval: .timed(now.addingTimeInterval(600), now.addingTimeInterval(900))),
      ScheduleRow(id: UUID(), title: "All day A", interval: .allDay("2026-01-05", "2026-01-06")),
      ScheduleRow(id: UUID(), title: "All day B", interval: .allDay("2026-01-05", "2026-01-06")),
    ]
    let agenda = snapshot.agenda(on: now, at: now, calendar: utc)
    let plan = AgendaPlan(cardsFor: agenda, height: 160, now: now, selected: true)
    #expect(plan.rows.count == 4)
    #expect(plan.rows.filter(\.next).map(\.item.row.title) == ["Appointment"])
    #expect(plan.hidden == 0)
    let compact = AgendaPlan(cardsFor: agenda, height: 60, now: now, selected: true)
    #expect(compact.rows.first?.item.row.title == "Appointment")
  }
}
