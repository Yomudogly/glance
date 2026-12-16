import CalendarCore
import Foundation
import Testing

@testable import DayviewUI

struct UpcomingScheduleTests {
  private var calendar: Calendar {
    var result = Calendar(identifier: .gregorian)
    result.timeZone = TimeZone(identifier: "America/New_York")!
    return result
  }

  // The seven-day interval spans a DST change.
  private var now: Date { ISO8601DateFormatter().date(from: "2026-03-07T16:00:00-05:00")! }

  private func schedule(_ rows: [ScheduleRow]) -> UpcomingSchedule {
    var snapshot = Snapshot.demo(at: now, calendar: calendar)
    snapshot.sources[0].rows = rows
    return UpcomingSchedule(
      snapshot: snapshot, overview: snapshot.agenda(at: now, calendar: calendar),
      now: now, calendar: calendar)
  }

  private func task(_ day: String) throws -> ScheduleRow {
    ScheduleRow(
      id: UUID(), title: "Task", interval: try #require(Interval.taskDay(day)), isTask: true)
  }

  private func meeting(_ seconds: Double) -> ScheduleRow {
    ScheduleRow(
      id: UUID(), eventID: UUID(), title: "Meeting",
      interval: .timed(now.addingTimeInterval(seconds), now.addingTimeInterval(seconds + 1800)))
  }

  @Test func singleItemPrefersTodayBeforeTomorrow() throws {
    let today = try task("2026-03-07")
    let tomorrow = meeting(86400)
    let expired = meeting(-3600)
    let active = meeting(-60)
    let upcoming = meeting(600)
    #expect(schedule([expired, tomorrow, today]).first?.id == today.id)
    #expect(schedule([tomorrow, today, upcoming]).first?.id == upcoming.id)
    #expect(schedule([upcoming, today, active]).first?.id == active.id)
    #expect(schedule([expired, tomorrow]).days.first?.offset == 1)
    #expect(schedule([expired]).first == nil)
  }

  @Test func weekIsCivilAndDoesNotRepeatMultiDayItems() throws {
    let trip = ScheduleRow(id: UUID(), title: "Away", interval: .allDay("2026-03-08", "2026-03-11"))
    let finalDay = try task("2026-03-13")
    let followingWeek = try task("2026-03-14")
    let week = schedule([followingWeek, trip, finalDay])
    #expect(week.days.map(\.offset) == [1, 6])
    #expect(week.count == 2)
    #expect(week.first?.id == trip.id)
    #expect(schedule([finalDay]).first?.id == finalDay.id)
    #expect(schedule([followingWeek]).first == nil)
  }

  @Test func noOrphanedHeadersOrClippedCards() throws {
    var rows = (0..<35).map { meeting(Double($0 + 1) * 1200) }
    rows.append(try task("2026-03-07"))
    let schedule = schedule(rows)
    for height: CGFloat in [211, 235, 255, 297] {
      let list = ScheduleList(schedule: schedule, height: height)
      let used = list.entries.reduce(CGFloat.zero) { sum, entry in
        sum + entry.row.height + (entry.row.heading == nil ? 0 : ScheduleList.headingHeight)
      }
      #expect(list.entries.first?.row.heading == "Today")
      #expect(list.entries.first?.row.next == true)
      #expect(list.entries.contains { $0.row.item.row.isTask })
      #expect(list.hidden + list.entries.count == rows.count)
      #expect(used + ScheduleList.overflowHeight <= height)
      #expect(list.entries.allSatisfy { $0.row.height >= 32 })
    }
  }
}
