import CalendarCore
import Foundation
import Testing
import WidgetKit

@testable import DayviewUI

struct WidgetTests {
  private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    calendar.locale = Locale(identifier: "en_US")
    return calendar
  }()

  @Test @MainActor
  func monthAlignmentAndLeapDay() throws {
    var calendar = utc
    calendar.firstWeekday = 2
    let date = try #require(calendar.date(from: DateComponents(year: 2024, month: 2, day: 29)))
    let leap = MonthGrid(date: date, calendar: calendar, rowHeight: 18)
    #expect(leap.dayNumber(at: 2) == nil)
    #expect(leap.dayNumber(at: 3) == 1)  // Thursday in a Monday-first week
    #expect(leap.dayNumber(at: 31) == 29)
    #expect(leap.dayNumber(at: 32) == nil)

    calendar.firstWeekday = 1
    let august = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 1)))
    let sixWeeks = MonthGrid(date: august, calendar: calendar, rowHeight: 18)
    #expect(sixWeeks.weeks == 6)
    #expect(sixWeeks.dayNumber(at: 6) == 1)
    #expect(sixWeeks.dayNumber(at: 36) == 31)
    #expect(sixWeeks.height == 126)
  }

  @Test
  func mediumCardsRetainSeparateActionsAndTomorrowHeading() throws {
    let now = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 9)))
    let demo = Snapshot.demo(at: now, calendar: utc).agenda(at: now, calendar: utc)
    let meeting = try #require(demo.today.first { $0.canJoin })
    let agenda = Agenda(state: .ready, today: [meeting], tomorrow: demo.tomorrow)
    let plan = AgendaPlan(cardsFor: agenda, height: 138)
    #expect(plan.rows.count == 3)
    #expect(plan.hidden == 0)
    #expect(plan.rows.map(\.heading) == [nil, "Tomorrow", nil])
    let first = try #require(plan.rows.first)
    #expect(first.details)
    let event = try #require(first.item.row.eventID)
    let join = try #require(first.item.row.joinID)
    #expect(Route.event(event).url != Route.join(join).url)
    #expect(plan.rows.map(\.height).reduce(0, +) + AgendaPlan.headingHeight <= 138)
  }

  @Test func mediumToolbarSharesFirstDayHeadingAndLeavesCompleteCards() throws {
    let now = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 9)))
    let demo = Snapshot.demo(at: now, calendar: utc).agenda(at: now, calendar: utc)
    let tomorrowOnly = Agenda(state: .ready, tomorrow: demo.tomorrow)
    let plan = AgendaPlan(cardsFor: tomorrowOnly, height: 118 - AgendaPlan.toolbarHeight)
    #expect(plan.toolbarTitle == "Tomorrow")
    #expect(plan.rows.first?.heading == nil)
    #expect(plan.rows.first?.next == true)
    #expect(AgendaPlan(cardsFor: Agenda(state: .ready), height: 118).toolbarTitle == "Agenda")
    #expect(AgendaPlan.toolbarHeight >= 24)
    for height: CGFloat in [118, 132, 138] {
      for health: CGFloat in [0, 32] {
        let available = height - AgendaPlan.toolbarHeight - health
        let layout = AgendaPlan(cardsFor: demo, height: available)
        #expect(layout.toolbarTitle == "Today")
        #expect(layout.rows.contains { $0.details && $0.item.canJoin })
        let used = layout.rows.reduce(CGFloat.zero) {
          $0 + $1.height + ($1.heading == nil ? 0 : AgendaPlan.headingHeight)
        }
        #expect(used <= available)
      }
    }
  }

  @Test @MainActor
  func mediumFitsSixWeeksAndKeepsCompleteCards() throws {
    var calendar = utc
    calendar.firstWeekday = 1
    let date = try #require(
      calendar.date(from: DateComponents(year: 2026, month: 8, day: 1, hour: 9)))
    let month = MonthGrid(date: date, calendar: calendar, rowHeight: 20, fittingHeight: 91)
    #expect(month.weeks == 6)
    #expect(month.height == 91)
    #expect(month.adjacentDay(at: 0) == 26)
    #expect(month.adjacentDay(at: 37) == 1)
    let agenda = Snapshot.demo(at: date, calendar: calendar).agenda(at: date, calendar: calendar)
    for height: CGFloat in [86, 118, 138] {
      let plan = AgendaPlan(cardsFor: agenda, height: height)
      #expect(plan.rows.filter(\.details).map(\.item).first?.canJoin == true)
      #expect(plan.rows.allSatisfy { $0.height >= 28 })
      #expect(plan.rows.map(\.height).reduce(0, +) <= height)
      #expect(plan.hidden == agenda.items.count - plan.rows.count)
    }
  }

  @Test
  func datedTasksKeepTheirOwnRowsAndNeverDisplaceTheNextMeeting() throws {
    let now = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 9)))
    var demo = Snapshot.demo(at: now, calendar: utc)
    let day = try #require(Interval.taskDay("2026-12-15"))
    let tasks = (1...4).map {
      ScheduleRow(id: UUID(), title: "Task \($0)", interval: day, isTask: true)
    }
    demo.sources[0].rows += tasks
    let mixed = demo.agenda(at: now, calendar: utc)
    for height: CGFloat in [91, 105, 111] {
      let cards = AgendaPlan(cardsFor: mixed, height: height)
      let task = try #require(cards.rows.first { $0.item.row.isTask })
      #expect(task.item.row.eventID == nil && !task.item.canJoin && !task.next)
      #expect(task.item.description(clock: .twentyFour).hasPrefix("Today, Task, "))
      #expect(cards.rows.contains { $0.next && $0.item.canJoin })
      #expect(cards.hidden == mixed.items.count - cards.rows.count)
    }
    let large = AgendaPlan(mixed, large: true, rowHeight: 25, height: 120)
    #expect(large.rows.contains { $0.item.row.isTask })
    let tasksToday = Agenda(
      state: .ready, today: mixed.today.filter { $0.row.isTask },
      tomorrow: mixed.tomorrow)
    for height: CGFloat in [91, 105] {
      let split = AgendaPlan(cardsFor: tasksToday, height: height)
      #expect(split.rows.first?.item.row.isTask == true)
      #expect(split.rows.contains { $0.heading == "Tomorrow" && $0.next })
    }
    let tight = AgendaPlan(cardsFor: tasksToday, height: 59)
    #expect(tight.toolbarTitle == "Tomorrow")
    #expect(tight.rows.first?.next == true && tight.rows.first?.details == true)
    let tasksOnly = Agenda(state: .ready, today: tasksToday.today)
    let plan = AgendaPlan(cardsFor: tasksOnly, height: 105)
    #expect(plan.rows.count == 3 && plan.hidden == 1)
  }

  @Test
  func denseAgendaReservesCompleteRowsAndCountsOverflow() throws {
    let now = try #require(utc.date(from: DateComponents(year: 2026, month: 5, day: 8, hour: 9)))
    var sample = Snapshot.demo(at: now, calendar: utc)
    let extra = (0..<40).map { index in
      ScheduleRow(
        id: UUID(), title: "Item \(index)",
        interval: .timed(now.addingTimeInterval(3600), now.addingTimeInterval(5400)))
    }
    sample.sources[0].rows += extra
    let agenda = sample.agenda(at: now, calendar: utc)
    let plan = AgendaPlan(agenda, large: false, rowHeight: 25, height: 108)
    #expect(plan.rows.count == 4)
    #expect(plan.rows.first?.item.allDay == true)
    #expect(plan.rows[1].next && plan.rows[1].item.canJoin)
    #expect(plan.rows.allSatisfy { $0.height >= 24 })
    #expect(plan.rows.map(\.height).reduce(0, +) <= 108)
    #expect(plan.hidden == agenda.items.count - 4)

    let compact = AgendaPlan(agenda, large: false, rowHeight: 25, height: 44)
    #expect(compact.rows.count == 1)
    #expect(compact.rows.first?.item.canJoin == true)
  }

  @Test
  func groupHeadingsHaveAVisibleRow() throws {
    let now = try #require(utc.date(from: DateComponents(year: 2026, month: 5, day: 8, hour: 9)))
    let demo = Snapshot.demo(at: now, calendar: utc).agenda(at: now, calendar: utc)
    let agenda = Agenda(state: .ready, today: Array(demo.today.prefix(2)), tomorrow: demo.tomorrow)
    let plan = AgendaPlan(agenda, large: true, rowHeight: 25, height: 108)
    #expect(plan.rows.compactMap(\.heading) == ["Today"])
    let moreSpace = AgendaPlan(agenda, large: true, rowHeight: 25, height: 109)
    #expect(moreSpace.rows.compactMap(\.heading) == ["Today", "Tomorrow"])
    #expect(moreSpace.rows.last?.item.tomorrow == true)
  }

  @Test @MainActor
  func onlySmallRecoveryStatesChangeTheBackgroundTarget() {
    let now = Date(timeIntervalSince1970: 1_780_000_000)
    for (state, route) in [
      (ScheduleState.connect, Route.accounts), (.choose, .calendars),
      (.reconnect, .accounts), (.refresh, .refresh), (.retry, .refresh),
      (.loading, .calendar),
    ] {
      let snapshot = Snapshot(produced: now, zone: "UTC", state: state)
      #expect(
        ScheduleView(snapshot: snapshot, date: now, family: .systemSmall).rootURL == route.url)
      #expect(
        ScheduleView(snapshot: snapshot, date: now, family: .systemMedium).rootURL
          == Route.calendar.url)
      #expect(
        ScheduleView(snapshot: snapshot, date: now, family: .systemLarge).rootURL
          == Route.calendar.url)
    }
    #expect(
      ScheduleView(snapshot: .demo(at: now), date: now, family: .systemSmall).rootURL
        == Route.calendar.url)
  }
}
